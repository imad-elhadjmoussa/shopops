# ShopOps: Retail Store on Amazon EKS

This project provisions the AWS foundation with Terraform and deploys the AWS
Retail Store sample app to EKS. The guide covers the requested first three
steps: initialization and FinOps, Terraform infrastructure, and the five
microservices with the cart service backed by DynamoDB.

Reference application: <https://github.com/aws-containers/retail-store-sample-app>

> Commands use PowerShell on Windows. Run them from this project directory
> unless a command first changes directory.

## Project layout

```text
mini-project/
|-- terraform/                  # VPC, EKS, ECR, DynamoDB, remote state config
|-- k8s/
|   |-- retail-store.yaml       # Unified upstream sample-app manifest
|   |-- cart-dynamodb-patch.json
|   `-- ui-lb-patch.json
|-- scripts/
|   |-- verify-infra.ps1
|   |-- ebs-test.yaml
|   `-- cleanup.sh              # Legacy PowerShell content; do not run as Bash
|-- .gitignore
`-- README.md
```

## Important cost and safety notes

- An AWS budget is an alert, not a spending limit. Learner Lab permissions may
  prevent creating a Budgets alert; keep checking the lab credit indicator.
- EKS control planes, EC2 worker nodes, public load balancers, ECR storage, and
  data transfer may incur charges. Destroy the cluster when finished.
- The VPC intentionally has two public subnets and no NAT Gateway to reduce
  cost. The EKS endpoint is public.
- Terraform destroy removes the EKS/VPC resources, ECR repositories, and the
  application DynamoDB tables (including their data). It does not remove the
  remote-state bucket or its lock table.
- Do not commit AWS credentials, Terraform state/plans, or local variable files.
  The root `.gitignore` excludes these.

## Step 1: Initialization and FinOps

### Prerequisites and repository

Install Git, AWS CLI, Terraform, and kubectl. Fork the reference repository on
GitHub and name the fork `shopops`, then clone your fork. If this directory is
already your local project checkout, do not clone it over itself.

```powershell
git clone https://github.com/<YOUR_GITHUB_USERNAME>/shopops.git
cd shopops
```

Start the AWS Academy Learner Lab and configure AWS CLI credentials using the
temporary values shown under **AWS Details > AWS CLI**. Never paste credentials
into project files.

```powershell
aws configure set region us-east-1
aws sts get-caller-identity
aws iam get-role --role-name LabRole
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$REGION = "us-east-1"
$BUCKET = "shopops-tfstate-$ACCOUNT"
```

The STS command should return the active account. The IAM command verifies the
pre-created `LabRole` required by Terraform. If it is denied, stop and resolve
the Learner Lab permission issue before provisioning.

### Create a monthly $10 budget alert

Replace the sample address with an email you can access. The alert below fires
when actual monthly cost reaches the $10 limit. AWS Budgets may be unavailable
in some Learner Lab accounts.

```powershell
@'
{
  "BudgetName": "shopops-10usd",
  "BudgetLimit": { "Amount": "10", "Unit": "USD" },
  "TimeUnit": "MONTHLY",
  "BudgetType": "COST"
}
'@ | Set-Content -Path budget.json -Encoding ascii

@'
[
  {
    "Notification": {
      "NotificationType": "ACTUAL",
      "ComparisonOperator": "GREATER_THAN",
      "Threshold": 100,
      "ThresholdType": "PERCENTAGE"
    },
    "Subscribers": [
      { "SubscriptionType": "EMAIL", "Address": "you@example.com" }
    ]
  }
]
'@ | Set-Content -Path notifications.json -Encoding ascii

aws budgets create-budget --account-id $ACCOUNT `
  --budget file://budget.json `
  --notifications-with-subscribers file://notifications.json
```

If Budgets returns `AccessDenied`, use the Learner Lab credit indicator instead.
Do not treat the budget as a hard cap.

### Create the Terraform remote-state resources

The bucket name is globally unique because it includes the AWS account ID. The
bucket and lock table are created once, outside Terraform, so `terraform
destroy` cannot delete the state it needs.

```powershell
aws s3api create-bucket --bucket $BUCKET --region $REGION
aws s3api put-bucket-versioning --bucket $BUCKET `
  --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket $BUCKET `
  --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
aws s3api put-bucket-encryption --bucket $BUCKET `
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

aws dynamodb create-table --table-name shopops-tflock `
  --attribute-definitions AttributeName=LockID,AttributeType=S `
  --key-schema AttributeName=LockID,KeyType=HASH `
  --billing-mode PAY_PER_REQUEST --region $REGION
```

These create commands are for first-time setup. If either resource already
exists, do not create it again; verify it instead:

```powershell
aws s3api get-bucket-versioning --bucket $BUCKET
aws dynamodb describe-table --table-name shopops-tflock `
  --query "Table.TableStatus"
```

Expected: bucket versioning is `Enabled` and the table becomes `ACTIVE`.

## Step 2: Terraform foundation

The Terraform configuration creates:

- A VPC, internet gateway, and two tagged public subnets (no NAT Gateway).
- Five ECR repositories: `retail-ui`, `retail-catalog`, `retail-cart`,
  `retail-orders`, and `retail-checkout`.
- An EKS cluster and a managed node group using the pre-created `LabRole`.
- Two `t3.medium` worker nodes and the `aws-ebs-csi-driver` add-on.
- DynamoDB tables `shopops-carts` and `shopops-incidents`.

The assignment specifies EKS 1.30, which may no longer be offered for new
clusters. Check the versions available to your account before applying. The
current Terraform default is in `terraform/variables.tf`; change
`kubernetes_version` there to a version AWS currently offers if necessary.

```powershell
aws eks describe-cluster-versions `
  --query "clusterVersions[].[clusterVersion,status]" --output table
```

The worker nodes and cluster reuse `LabRole`; Terraform does not create IAM
roles. Before Step 3, confirm that the role has the DynamoDB permissions the
cart service needs for the `shopops-carts` table and its index. The node role
also supplies pod credentials in this Learner Lab setup.

Initialize, inspect, and apply the plan:

```powershell
Set-Location .\terraform
terraform init -backend-config="bucket=$BUCKET"
terraform fmt -check -recursive
terraform validate
terraform plan -out tfplan
```

Review the plan before applying. It should not create IAM roles. If it is
correct, apply it and reconnect kubectl:

```powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$REGION = "us-east-1"
$BUCKET = "shopops-tfstate-$ACCOUNT"
```

```powershell
terraform apply tfplan
Set-Location ..
aws eks update-kubeconfig --name eks-shopops --region $REGION
kubectl get nodes
aws eks describe-addon --cluster-name eks-shopops `
  --addon-name aws-ebs-csi-driver --query "addon.status"
terraform -chdir=terraform output
```

Expected: two `Ready` nodes and an `ACTIVE` EBS CSI add-on. Terraform state
should be stored at `s3://<account-specific-bucket>/shopops/terraform.tfstate`.

## Step 3: Deploy the retail app and connect cart to DynamoDB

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

### Step 3 deliverable: open the application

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

Keep the S3 state bucket and `shopops-tflock` table for later runs. The
Terraform-managed DynamoDB tables, ECR repositories, VPC, and EKS cluster are
deleted by destroy. Review AWS resources after cleanup to ensure no load
balancer or unattached EBS volume remains.

Steps 4 and 5: see [README-JENKINS-MONITORING.md](README-JENKINS-MONITORING.md)