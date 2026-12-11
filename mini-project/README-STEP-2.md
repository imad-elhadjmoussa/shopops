# Step 2: Terraform foundation

> Complete [Step 1](README-STEP-1.md) first in the same PowerShell session. It defines `$BUCKET`, `$REGION`, and your AWS account context.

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

Continue to [Step 3: Deploy the retail app](README-STEP-3.md).
