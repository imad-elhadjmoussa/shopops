# Step 3: Deploy the retail app and connect cart to DynamoDB

> Complete [Step 2](README-STEP-2.md) first and ensure the cluster and EBS CSI add-on are ready.

The unified manifest includes the `ui`, `catalog`, `carts`, `orders`, and
`checkout` application deployments plus their supporting databases and
services. The UI Service in the manifest is already `type: LoadBalancer`.
Application images currently come from the public AWS sample-app registry;
creating ECR repositories does not build or push images into them.

Create the namespace, apply the manifest and configure cart persistence:

```powershell
kubectl create namespace retail --dry-run=client -o yaml |
  kubectl apply -f -
kubectl apply -n retail -f .\k8s\retail-store.yaml
kubectl patch configmap carts -n retail --type merge `
  --patch-file .\k8s\cart-dynamodb-patch.json
kubectl patch service ui -n retail --type merge `
  --patch-file .\k8s\ui-lb-patch.json
kubectl rollout restart deployment/carts -n retail
kubectl wait --for=condition=available deployment --all -n retail `
  --timeout=300s
```

The cart patch selects the Terraform-created `shopops-carts` table in
`us-east-1`, removes the local DynamoDB endpoint/table-creation settings and
placeholder AWS credentials, and lets the AWS SDK use the worker role. Never
put AWS access keys in a ConfigMap or commit them to the repository.
Check the deployments, public UI address, and table:

```powershell
kubectl get deployments,services -n retail
kubectl get service ui -n retail
aws dynamodb describe-table --table-name shopops-carts `
  --query "Table.TableStatus"
```

Wait for the UI Service to show an external hostname/address, then open it in a
browser. If the cart cannot reach DynamoDB, inspect its logs and confirm the
worker `LabRole` has the required DynamoDB permissions:

```powershell
kubectl logs deployment/carts -n retail
```

## Step 3 deliverable: open the application

When the deployments are available, the deliverable is a running Retail Store
website exposed through an AWS load balancer. Check the UI Service:

```powershell
kubectl get service ui -n retail
```

Wait until `EXTERNAL-IP` shows the load balancer hostname, then open
`http://<load-balancer-hostname>` in a browser. Load balancer provisioning can
take a few minutes. Verify that the application deployments and pods are
running with:

```powershell
kubectl get deployments,pods,services -n retail
```

The cart service is configured to use the Terraform-created `shopops-carts`
DynamoDB table. ECR repositories are created in Step 2, but the current
Kubernetes manifest uses public sample-app images; Step 3 does not build or
push images to ECR.

## Verify and clean up

The infrastructure health check is available after Terraform is applied:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\verify-infra.ps1
```

Use the health check at this point. Do not destroy the cluster until you have
completed [Step 4](README-STEP-4.md) and [Step 5](README-STEP-5.md).

Before destroying the cluster, delete the LoadBalancer Service and wait for
AWS to remove its load balancer. Then destroy only after confirming the active
Terraform workspace/backend is the intended one:

```powershell
kubectl delete service ui -n retail
kubectl get service ui -n retail
Set-Location .\terraform
terraform plan -destroy
terraform destroy
```

Run the commands above from the `mini-project` directory. If PowerShell is
already in `mini-project\terraform`, do not run `Set-Location .\terraform`
again; run the Terraform commands from the current directory.

If `kubectl` reports that the `retail` namespace or `ui` Service is not found,
it is already absent from the current Kubernetes context. Confirm the context
before continuing:

```powershell
kubectl config current-context
kubectl get nodes
```

If Terraform reports `Cluster has nodegroups`, inspect the node groups and
their status before retrying cluster deletion. Run these commands from the
`terraform` directory:

```powershell
aws eks list-nodegroups --cluster-name eks-shopops --region us-east-1
aws eks describe-nodegroup --cluster-name eks-shopops `
  --nodegroup-name shopops-workers --query "nodegroup.status" --output text
terraform state list | Select-String "aws_eks_node_group"
```

If a node group is `DELETING`, wait for it to disappear:

```powershell
aws eks wait nodegroup-deleted --cluster-name eks-shopops `
  --nodegroup-name shopops-workers --region us-east-1
```

For an `ACTIVE` or `DEGRADED` node group, check whether it is managed in
Terraform state and review `terraform plan -destroy`. Let Terraform delete a
tracked node group. If it is `DEGRADED`, inspect its reported health issues:

```powershell
aws eks describe-nodegroup --cluster-name eks-shopops `
  --nodegroup-name shopops-workers `
  --query "nodegroup.health.issues" --output table
```

Only if a node group exists in AWS but is absent from Terraform state, and you
have confirmed this is the cluster you intend to destroy, delete that orphaned
node group explicitly and wait for deletion:

```powershell
aws eks delete-nodegroup --cluster-name eks-shopops `
  --nodegroup-name shopops-workers --region us-east-1
aws eks wait nodegroup-deleted --cluster-name eks-shopops `
  --nodegroup-name shopops-workers --region us-east-1
```

After all node groups are gone, destroy the separate Step 6 remediation stack
as described in [Step 6 cleanup](README-STEP-6.md#clean-up). Then rerun
`terraform plan -destroy`, review it, and run `terraform destroy` again.

Keep the S3 state bucket and `shopops-tflock` table for later runs. The
Terraform-managed DynamoDB tables, ECR repositories, VPC, and EKS cluster are
deleted by destroy. Review AWS resources after cleanup to ensure no load
balancer or unattached EBS volume remains.

Continue with [Step 4: Jenkins CI/CD](README-STEP-4.md).
