Destroy and rebuild

Your Terraform files, the k8s\ manifests, and the patch files all live on disk and in Git, so they survive a destroy. Only the cloud resources are deleted. Rebuilding is just replaying the same files.

What survives and what doesn't
Survives (you keep it)	Destroyed (rebuilt later)
terraform\*.tf, k8s\*.yaml, k8s\*.json, Jenkinsfile (in Git)	EKS cluster, nodes, VPC, load balancer
S3 state bucket shopops-tfstate-... and DynamoDB lock table shopops-tflock (created manually, outside Terraform)	shopops-carts and shopops-incidents tables and their data
	ECR repos and the images in them

The backend bucket and lock table are not destroyed, which is what you want. They cost almost nothing, and they let Terraform remember what it built.

Part A: Destroy

Run these in this order.

1. Refresh your Learner Lab credentials (new session means new keys and token), then check:

powershell
aws sts get-caller-identity

2. Delete Kubernetes things that created AWS resources outside Terraform:

powershell
aws eks update-kubeconfig --name eks-shopops --region us-east-1

# the LoadBalancer for 'ui' (otherwise it blocks VPC deletion)
kubectl delete svc ui -n retail

# only once you have done Step 5:
# helm uninstall monitoring -n monitoring
# kubectl delete pvc --all -n monitoring

Deleting the PVCs matters because they own EBS volumes, which keep billing if left behind. Wait about 1 minute for the load balancer to disappear.

3. Destroy the infrastructure:

powershell
cd C:\path\to\shopops\terraform
terraform destroy -auto-approve

This takes 10 to 15 minutes, mostly the EKS cluster and node group. You don't need to delete the pods or namespaces, because they disappear with the cluster.

4. Verify nothing is left running:

powershell
aws eks list-clusters --region us-east-1
aws elb describe-load-balancers --region us-east-1 --query "LoadBalancerDescriptions[].LoadBalancerName"
aws elbv2 describe-load-balancers --region us-east-1 --query "LoadBalancers[].LoadBalancerName"
aws ec2 describe-volumes --region us-east-1 --filters Name=status,Values=available --query "Volumes[].VolumeId"
aws ec2 describe-instances --region us-east-1 --filters Name=instance-state-name,Values=running --query "Reservations[].Instances[].InstanceId"
aws ecr describe-repositories --region us-east-1 --query "repositories[].repositoryName"

All of these should return []. Anything listed is still costing you money.

Part B: Rebuild later

1. Refresh credentials and check the account:

powershell
aws sts get-caller-identity

Your backend bucket name contains the account ID (562472357440). If the account ID is different, or the lab was reset and the bucket no longer exists, recreate the backend (see "If the lab was reset" below).

2. Recreate the infrastructure:

powershell
cd C:\path\to\shopops\terraform
terraform init
terraform plan
terraform apply -auto-approve

This takes 10 to 15 minutes. terraform init is safe to repeat.

3. Reconnect kubectl and wait for the nodes:

powershell
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl get nodes

Wait for 2 nodes in Ready state.

4. Redeploy the app with all your settings:

powershell
cd C:\path\to\shopops

kubectl create namespace retail
kubectl apply -n retail -f k8s\retail-store.yaml
kubectl patch configmap carts -n retail --type merge --patch-file k8s\cart-dynamodb-patch.json
kubectl patch svc ui -n retail --type merge --patch-file k8s\ui-lb-patch.json
kubectl rollout restart deployment/carts -n retail
kubectl wait --for=condition=available deployment --all -n retail --timeout=300s
kubectl get svc ui -n retail

The new load balancer hostname is different each time, so use the new EXTERNAL-IP. The DynamoDB table is empty again (new cart, new data).

Make it one command each way

Windows can't run your cleanup.sh (that's bash), so save these as PowerShell scripts.

scripts\cleanup.ps1

powershell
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

scripts\deploy.ps1

powershell
$root = "$PSScriptRoot\.."
Set-Location "$root\terraform"
terraform init
terraform apply -auto-approve
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl wait --for=condition=Ready nodes --all --timeout=600s
Set-Location $root
kubectl create namespace retail
kubectl apply -n retail -f k8s\retail-store.yaml
kubectl patch configmap carts -n retail --type merge --patch-file k8s\cart-dynamodb-patch.json
kubectl patch svc ui -n retail --type merge --patch-file k8s\ui-lb-patch.json
kubectl rollout restart deployment/carts -n retail
kubectl wait --for=condition=available deployment --all -n retail --timeout=300s
kubectl get svc ui -n retail

Run them with:

powershell
powershell -ExecutionPolicy Bypass -File scripts\cleanup.ps1
powershell -ExecutionPolicy Bypass -File scripts\deploy.ps1
If the lab was reset

If terraform init says the bucket or lock table doesn't exist, recreate them with the same names as in your backend block, then run terraform init again:

powershell
aws s3api create-bucket --bucket shopops-tfstate-562472357440 --region us-east-1
aws dynamodb create-table --table-name shopops-tflock --attribute-definitions AttributeNa