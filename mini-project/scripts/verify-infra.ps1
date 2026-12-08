$ErrorActionPreference = "Continue"
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET  = "shopops-tfstate-562472357440"

function Check($name, [scriptblock]$test) {
  try { $ok = & $test } catch { $ok = $false }
  if ($ok) { Write-Host "[PASS] $name" -ForegroundColor Green }
  else     { Write-Host "[FAIL] $name" -ForegroundColor Red }
}

Write-Host "`n--- AWS & Terraform ---"
Check "AWS credentials valid"          { $ACCOUNT -match '^\d{12}$' }
Check "Terraform state in S3"          { (aws s3 ls "s3://$BUCKET/shopops/") -match "terraform.tfstate" }
Check "Terraform plan has no changes"  { Push-Location terraform; terraform plan -detailed-exitcode -input=false 2>&1 | Out-Null; $c = $LASTEXITCODE; Pop-Location; $c -eq 0 }

Write-Host "`n--- Network & EKS ---"
Check "VPC 10.0.0.0/16 exists"         { (aws ec2 describe-vpcs --filters "Name=cidr,Values=10.0.0.0/16" "Name=tag:Name,Values=shopops-vpc" --query "Vpcs[0].VpcId" --output text) -match "^vpc-" }
Check "2 public subnets"               { @((aws ec2 describe-subnets --filters "Name=tag:Name,Values=shopops-public-*" --query "Subnets[].SubnetId" --output text) -split "\s+").Count -eq 2 }
Check "No NAT Gateway (cost)"          { @(aws ec2 describe-nat-gateways --filter "Name=state,Values=available,pending" --query "NatGateways[].NatGatewayId" --output text | Where-Object { $_ }).Count -eq 0 }
Check "EKS cluster ACTIVE"             { (aws eks describe-cluster --name eks-shopops --query cluster.status --output text) -eq "ACTIVE" }
Check "Node group ACTIVE"              { (aws eks describe-nodegroup --cluster-name eks-shopops --nodegroup-name shopops-workers --query nodegroup.status --output text) -eq "ACTIVE" }
Check "EBS CSI add-on ACTIVE"          { (aws eks describe-addon --cluster-name eks-shopops --addon-name aws-ebs-csi-driver --query addon.status --output text) -eq "ACTIVE" }

Write-Host "`n--- Kubernetes ---"
Check "kubectl can reach the cluster"  { kubectl get ns 2>&1 | Out-Null; $LASTEXITCODE -eq 0 }
Check "2 nodes Ready"                  { @(kubectl get nodes --no-headers | Where-Object { $_ -match "\sReady\s" }).Count -eq 2 }
Check "All kube-system pods Running"   { @(kubectl get pods -n kube-system --no-headers | Where-Object { $_ -notmatch "Running" }).Count -eq 0 }
Check "ebs-csi-controller 6/6"         { @(kubectl get pods -n kube-system --no-headers | Where-Object { $_ -match "ebs-csi-controller.*6/6" }).Count -ge 1 }
Check "Nodes have IMDS hop limit 2"    { @((aws ec2 describe-instances --filters "Name=tag:eks:cluster-name,Values=eks-shopops" "Name=instance-state-name,Values=running" --query "Reservations[].Instances[].MetadataOptions.HttpPutResponseHopLimit" --output text) -split "\s+" | Where-Object { $_ -ne "2" }).Count -eq 0 }

Write-Host "`n--- Storage (EBS gp3 volume end-to-end) ---"
Check "gp3 volume mounts in a pod"     {
  kubectl apply -f scripts/ebs-test.yaml 2>&1 | Out-Null
  kubectl wait --for=condition=Ready pod/test-pod --timeout=150s 2>&1 | Out-Null
  $c = $LASTEXITCODE
  kubectl delete -f scripts/ebs-test.yaml --wait=false 2>&1 | Out-Null
  $c -eq 0
}

Write-Host "`n--- Registry & Data ---"
Check "5 ECR repos"                    { @((aws ecr describe-repositories --query "repositories[?starts_with(repositoryName,'retail-')].repositoryName" --output text) -split "\s+").Count -eq 5 }
Check "DynamoDB carts ACTIVE"          { (aws dynamodb describe-table --table-name shopops-carts --query Table.TableStatus --output text) -eq "ACTIVE" }
Check "DynamoDB incidents ACTIVE"      { (aws dynamodb describe-table --table-name shopops-incidents --query Table.TableStatus --output text) -eq "ACTIVE" }
Write-Host ""
