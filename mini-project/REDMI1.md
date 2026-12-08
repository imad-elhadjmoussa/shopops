ShopOps: Roadmap and Step 1 (Windows)
Roadmap
Step	Goal	Main tools
1	Setup, FinOps, Terraform remote state	Git, AWS CLI
2	VPC, EKS and ECR with Terraform	Terraform
3	Deploy the 5 microservices and DynamoDB carts	kubectl
4	Jenkins CI/CD pipeline	Terraform, Jenkins, Docker, Trivy
5	Prometheus and Grafana	Helm
6	CloudWatch, SNS, Lambda	AWS CLI, Python
7	HPA, rollback, post-mortem, cleanup	kubectl, Terraform
Step 1: Initialization & FinOps (~1 h)

Use PowerShell for everything below. Open it as a normal user, not necessarily as admin.

1.1 Install the tools
powershell
winget install --id Git.Git -e
winget install --id Amazon.AWSCLI -e
winget install --id Hashicorp.Terraform -e
winget install --id Kubernetes.kubectl -e
winget install --id Helm.Helm -e
winget install --id Docker.DockerDesktop -e   # optional now, useful later

Close and reopen PowerShell, then verify:

powershell
git --version
aws --version
terraform -version
kubectl version --client
helm version
1.2 Fork and clone the repository
In your browser, open https://github.com/aws-containers/retail-store-sample-app and click Fork.
Set the repository name to shopops.
Clone your fork:
powershell
cd $HOME\Documents
git clone https://github.com/<YOUR_GITHUB_USERNAME>/shopops.git
cd shopops
git config user.name "Your Name"
git config user.email "you@example.com"
1.3 Connect the AWS CLI to Learner Lab
In AWS Academy, open your course, then Learner Lab, and click Start Lab. Wait for the green dot.
Click AWS Details, then AWS CLI: Show, and copy the three values.
Create the credentials file:
powershell
mkdir $HOME\.aws -Force
notepad $HOME\.aws\credentials

Paste this in, with your own values, and save:

ini
[default]
aws_access_key_id=ASIA...
aws_secret_access_key=...
aws_session_token=...
Set the region:
powershell
aws configure set region us-east-1
aws configure set output json

⚠️ These credentials expire when the lab session ends (about 4 h). Each time you restart the lab, repeat 1.3 with the new values. Never commit this file to Git. It lives in ~\.aws, outside your repo, which is good.

1.4 Verify your identity and LabRole
powershell
aws sts get-caller-identity
aws iam get-role --role-name LabRole

The first command should show your account ID. The second should return JSON with the role's ARN. Save the account ID in a variable for the next steps:

powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$ACCOUNT
1.5 Create the $10 budget alert

Write the two JSON files. -Encoding ascii avoids a BOM that breaks the AWS CLI:

powershell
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
      "Threshold": 80,
      "ThresholdType": "PERCENTAGE"
    },
    "Subscribers": [
      { "SubscriptionType": "EMAIL", "Address": "you@example.com" }
    ]
  }
]
'@ | Set-Content -Path notifications.json -Encoding ascii

aws budgets create-budget --account-id $ACCOUNT --budget file://budget.json --notifications-with-subscribers file://notifications.json

Replace you@example.com with your real email. If you get an AccessDenied error, Learner Lab restricts the Budgets service. That is expected on some labs. In that case, use the credit counter at the top of the Learner Lab page as your budget tracker and mention it in your README.

1.6 Create the Terraform state bucket and lock table

Bucket names are globally unique, so we include the account ID:

powershell
$BUCKET = "shopops-tfstate-$ACCOUNT"

# S3 bucket (no LocationConstraint in us-east-1)
aws s3api create-bucket --bucket $BUCKET --region us-east-1

# Versioning (lets you recover a bad state file)
aws s3api put-bucket-versioning --bucket $BUCKET --versioning-configuration Status=Enabled

# Block all public access
aws s3api put-public-access-block --bucket $BUCKET --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

# DynamoDB lock table (Terraform requires the key name LockID)
aws dynamodb create-table `
  --table-name shopops-tf-lock `
  --attribute-definitions AttributeName=LockID,AttributeType=S `
  --key-schema AttributeName=LockID,KeyType=HASH `
  --billing-mode PAY_PER_REQUEST `
  --region us-east-1

PowerShell uses the backtick ` for line continuation, not \.

1.7 Verify everything
powershell
aws s3 ls | Select-String shopops
aws dynamodb describe-table --table-name shopops-tf-lock --query "Table.TableStatus"
aws s3api get-bucket-versioning --bucket $BUCKET

You should see your bucket, "ACTIVE" for the table, and "Status": "Enabled".

1.8 Prepare the repo and commit

Keep secrets and local files out of Git:

powershell
@'
.terraform/
*.tfstate
*.tfstate.backup
*.tfvars
.aws/
budget.json
notifications.json
'@ | Add-Content -Path .gitignore -Encoding ascii

mkdir terraform, scripts -Force
git add .gitignore
git commit -m "Step 1: init FinOps, gitignore"
git push origin main

If your fork's default branch is master, use that instead of main.

✅ Step 1 checklist
[ ] Tools installed and working
[ ] Fork shopops cloned locally
[ ] aws sts get-caller-identity works
[ ] LabRole verified
[ ] Budget created (or lab credit tracker noted)
[ ] S3 state bucket (versioned) and DynamoDB lock table shopops-tf-lock exist
[ ] .gitignore committed and pushed

Note for later: the PDF uses EKS v1.30. By now (Dec 2026) that version may be past standard support or unavailable, so we'll check which versions are offered at the start of Step 2.

Tell me when Step 1 is done, or paste any error you hit, and we'll move on to Step 2 (Terraform: VPC, EKS, ECR).


Step 2: Terraform Foundation (VPC, EKS, ECR, DynamoDB) (~3 h)

Run everything in PowerShell, from the shopops folder.

2.0 Pick the EKS version first

The PDF uses EKS 1.30, which is out of date. AWS's current docs list 1.34 to 1.37 under standard support and 1.31 to 1.33 under extended support, which costs extra per cluster hour. Check what your account offers:

powershell
cd $HOME\Documents\shopops
aws eks describe-cluster-versions --query "clusterVersions[].[clusterVersion,status]" --output table

I use 1.34 below because it shows as standard support in the sources I found. If your table shows 1.34 as EXTENDED_SUPPORT, change cluster_version in variables.tf to a version marked STANDARD_SUPPORT.

Also fix this in the PDF's main.tf: attribute { name = "id"; type = "S" } on one line is invalid Terraform. Attributes must be on separate lines, as in the files below.

2.1 Create the Terraform files

I split the code into several files. Single-quoted here-strings (@' ... '@) stop PowerShell from touching $ and quotes. The closing '@ must start at the beginning of a line.

versions.tf (provider and remote state)

powershell
cd terraform

@'
terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  # bucket is passed at init time (see 2.2) so no account ID is hardcoded
  backend "s3" {
    key            = "shopops/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "shopops-tf-lock"
    encrypt        = true
  }
}

provider "aws" {
  region = var.region
}
'@ | Set-Content versions.tf -Encoding ascii

variables.tf

powershell
@'
variable "region" {
  type    = string
  default = "us-east-1"
}

variable "cluster_name" {
  type    = string
  default = "eks-shopops"
}

variable "cluster_version" {
  type    = string
  default = "1.34"
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

# Pinned: us-east-1e does not support the EKS control plane
variable "azs" {
  type    = list(string)
  default = ["us-east-1a", "us-east-1b"]
}

variable "services" {
  type    = list(string)
  default = ["ui", "catalog", "cart", "orders", "checkout"]
}
'@ | Set-Content variables.tf -Encoding ascii

vpc.tf (2 public subnets, no NAT Gateway)

powershell
@'
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "shopops-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "shopops-igw" }
}

resource "aws_subnet" "public" {
  count                   = length(var.azs)
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name                                        = "shopops-public-${count.index}"
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = { Name = "shopops-public-rt" }
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
'@ | Set-Content vpc.tf -Encoding ascii

ecr.tf (one repo per microservice)

powershell
@'
resource "aws_ecr_repository" "svc" {
  for_each             = toset(var.services)
  name                 = "retail-${each.key}"
  force_delete         = true
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}
'@ | Set-Content ecr.tf -Encoding ascii

dynamodb.tf (carts and incidents)

powershell
@'
resource "aws_dynamodb_table" "carts" {
  name         = "shopops-carts"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  attribute {
    name = "customerId"
    type = "S"
  }

  # The retail-store cart service queries by customerId
  global_secondary_index {
    name            = "idx_global_customerId"
    hash_key        = "customerId"
    projection_type = "ALL"
  }
}

resource "aws_dynamodb_table" "incidents" {
  name         = "shopops-incidents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}
'@ | Set-Content dynamodb.tf -Encoding ascii

eks.tf (cluster, node group and EBS CSI add-on, all with LabRole)

powershell
@'
data "aws_iam_role" "lab_role" {
  name = "LabRole"
}

resource "aws_eks_cluster" "shopops" {
  name     = var.cluster_name
  role_arn = data.aws_iam_role.lab_role.arn
  version  = var.cluster_version

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"
  }

  # Avoid extended-support charges if the version ages out
  upgrade_policy {
    support_type = "STANDARD"
  }

  vpc_config {
    subnet_ids              = aws_subnet.public[*].id
    endpoint_public_access  = true
    endpoint_private_access = false
  }
}

resource "aws_eks_node_group" "workers" {
  cluster_name    = aws_eks_cluster.shopops.name
  node_group_name = "shopops-workers"
  node_role_arn   = data.aws_iam_role.lab_role.arn
  subnet_ids      = aws_subnet.public[*].id
  instance_types  = ["t3.medium"]

  scaling_config {
    desired_size = 2
    min_size     = 2
    max_size     = 3
  }
}

resource "aws_eks_addon" "ebs_csi" {
  cluster_name = aws_eks_cluster.shopops.name
  addon_name   = "aws-ebs-csi-driver"

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.workers]
}
'@ | Set-Content eks.tf -Encoding ascii

outputs.tf

powershell
@'
output "cluster_name" {
  value = aws_eks_cluster.shopops.name
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.svc : k => r.repository_url }
}

output "carts_table" {
  value = aws_dynamodb_table.carts.name
}

output "incidents_table" {
  value = aws_dynamodb_table.incidents.name
}
'@ | Set-Content outputs.tf -Encoding ascii
2.2 Init, validate, plan

Re-set the variables if you opened a new PowerShell window or restarted the lab:

powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET  = "shopops-tfstate-$ACCOUNT"

terraform init -backend-config="bucket=$BUCKET"
terraform fmt
terraform validate
terraform plan -out tfplan

The plan should show about 20 resources to add. Check that it mentions LabRole only as a data source. It must not try to create any IAM role, because Learner Lab forbids that.

2.3 Apply (~12 to 15 min)
powershell
terraform apply tfplan

The EKS control plane takes about 8 to 10 minutes, then the nodes about 3 to 5 minutes. Billing starts now. The control plane costs roughly $0.10/h, and the 2 nodes cost extra. Don't leave the cluster running overnight, and finish Step 3 in the same session if possible.

2.4 Connect kubectl and verify
powershell
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl get nodes
kubectl get pods -n kube-system
aws eks describe-addon --cluster-name eks-shopops --addon-name aws-ebs-csi-driver --query "addon.status"
aws ecr describe-repositories --query "repositories[].repositoryName"
aws dynamodb list-tables
terraform output

Expected results:

2 nodes in Ready state
Pods in kube-system are Running, including ebs-csi-controller-*
The add-on status is "ACTIVE"
5 ECR repos (retail-ui, retail-catalog, and so on)
The tables shopops-carts, shopops-incidents and shopops-tf-lock
2.5 Verify the remote state
powershell
aws s3 ls "s3://$BUCKET/shopops/"

You should see terraform.tfstate. That proves the S3 backend works.

2.6 Commit
powershell
cd ..
Add-Content .gitignore "tfplan" -Encoding ascii
git add terraform .gitignore
git commit -m "Step 2: Terraform VPC, EKS, ECR, DynamoDB"
git push origin main

Commit .terraform.lock.hcl too, because it pins provider versions. The .terraform/ folder stays ignored.

Troubleshooting
Symptom	Likely cause and fix
ExpiredToken or InvalidClientTokenId	The lab session expired. Restart the lab and redo step 1.3.
Invalid/unsupported Kubernetes version	Change cluster_version to a version from the 2.0 table.
iam:CreateRole ... explicit deny	Some resource is trying to create a role. Don't add IRSA or OIDC roles. Reuse LabRole only.
Add-on DEGRADED or CREATE_FAILED	Run kubectl describe pod -n kube-system -l app=ebs-csi-controller. If it reports permission or credential errors, tell me and we'll adjust.
kubectl says Unauthorized	Run aws sts get-caller-identity. Make sure you're using the same lab session that created the cluster.
State lock error after a crash	terraform force-unlock <LOCK_ID>
Nodes stuck NotReady	Wait 3 minutes. If it persists, run kubectl describe node <name>.
✅ Step 2 checklist
[ ] Supported EKS version chosen
[ ] terraform apply succeeded with remote state in S3
[ ] kubectl get nodes shows 2 Ready nodes
[ ] EBS CSI add-on ACTIVE
[ ] 5 ECR repos and 2 DynamoDB tables exist
[ ] Code pushed to GitHub

If you stop here, run cd terraform; terraform destroy -auto-approve before closing the lab. terraform apply rebuilds everything in about 15 minutes.

Tell me when Step 2 is done, or paste any error, and we'll move on to Step 3 (deploy the 5 microservices and connect cart to DynamoDB).