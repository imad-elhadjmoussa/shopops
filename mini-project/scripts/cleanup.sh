$ErrorActionPreference = "Continue"
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl delete svc ui -n retail
if (helm list -n monitoring -q 2>$null) { helm uninstall monitoring -n monitoring }
kubectl delete pvc --all -n monitoring 2>$null
Start-Sleep -Seconds 60
Set-Location "$PSScriptRoot\..\terraform"
terraform destroy -auto-approve
Write-Host "--- Leftover check (all should be empty) ---"
aws eks list-clusters --region us-east-1
aws ec2 describe-volumes --region us-east-1 --filters Name=status,Values=available --query "Volumes[].VolumeId"
aws elb describe-load-balancers --region us-east-1 --query "LoadBalancerDescriptions[].LoadBalancerName"