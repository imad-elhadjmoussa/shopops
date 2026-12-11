<#
Full ShopOps teardown. Run from anywhere:  .\scripts\cleanup.ps1
Add -IncludeJenkins to also destroy the Jenkins EC2 instance (deletes its job and config).
Order matters: Kubernetes objects (load balancers, EBS volumes) -> remediation stack -> main Terraform.
#>
param([switch]$IncludeJenkins)

$ErrorActionPreference = "Continue"
$REGION  = "us-east-1"
$ACCOUNT = aws sts get-caller-identity --query Account --output text
if ($ACCOUNT -notmatch '^\d{12}$') { throw "AWS credentials are not valid. Refresh the Learner Lab credentials first." }
$BUCKET  = "shopops-tfstate-$ACCOUNT"
Set-Location "$PSScriptRoot\.."

Write-Host "`n=== 1/4 Kubernetes objects ===" -ForegroundColor Cyan
aws eks update-kubeconfig --name eks-shopops --region $REGION
kubectl delete -f k8s/load-generator.yaml --ignore-not-found
kubectl delete hpa ui -n retail --ignore-not-found
kubectl delete svc --all -n retail --ignore-not-found
if (helm list -n monitoring -q 2>$null) { helm uninstall monitoring -n monitoring }
kubectl delete pvc --all -n monitoring --ignore-not-found 2>$null
kubectl delete namespace monitoring --ignore-not-found 2>$null
kubectl delete storageclass gp3 --ignore-not-found 2>$null
Write-Host "Waiting 90 s for load balancers and EBS volumes to be released..."
Start-Sleep -Seconds 90

Write-Host "`n=== 2/4 Remediation stack (Step 6), only if it was deployed ===" -ForegroundColor Cyan
$remState = aws s3 ls "s3://$BUCKET/shopops/remediation.tfstate" 2>$null
if ($remState) {
  terraform -chdir=remediation/terraform init -backend-config="bucket=$BUCKET" -input=false
  terraform -chdir=remediation/terraform destroy -auto-approve
} else {
  Write-Host "No remediation state found: nothing to destroy."
}

Write-Host "`n=== 3/4 Main Terraform (EKS, VPC, ECR, DynamoDB) ===" -ForegroundColor Cyan
terraform -chdir=terraform init -backend-config="bucket=$BUCKET" -input=false
terraform -chdir=terraform destroy -auto-approve

if ($IncludeJenkins) {
  Write-Host "`n=== Jenkins instance ===" -ForegroundColor Cyan
  $MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
  terraform -chdir=jenkins/terraform init -backend-config="backend.hcl" -input=false
  terraform -chdir=jenkins/terraform destroy -auto-approve -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
}

Write-Host "`n=== 4/4 Leftover check (every list should be empty) ===" -ForegroundColor Cyan
Write-Host "EKS clusters:";            aws eks list-clusters --region $REGION --query "clusters" --output text
Write-Host "Unattached EBS volumes:";  aws ec2 describe-volumes --region $REGION --filters Name=status,Values=available --query "Volumes[].VolumeId" --output text
Write-Host "Classic load balancers:";  aws elb describe-load-balancers --region $REGION --query "LoadBalancerDescriptions[].LoadBalancerName" --output text
Write-Host "ALB/NLB:";                 aws elbv2 describe-load-balancers --region $REGION --query "LoadBalancers[].LoadBalancerName" --output text
Write-Host "NAT gateways:";            aws ec2 describe-nat-gateways --region $REGION --filter Name=state,Values=available,pending --query "NatGateways[].NatGatewayId" --output text
Write-Host "Running EC2 instances:";   aws ec2 describe-instances --region $REGION --filters Name=instance-state-name,Values=running --query "Reservations[].Instances[].[InstanceId,Tags[?Key=='Name']|[0].Value]" --output text
if (-not $IncludeJenkins) {
  Write-Host "`nNote: the Jenkins EC2 instance was kept. Stop it to save credits:" -ForegroundColor Yellow
  Write-Host "  aws ec2 stop-instances --instance-ids <id>   (or rerun with -IncludeJenkins to delete it)"
}
Write-Host "The state bucket ($BUCKET) and lock table are intentionally kept."
