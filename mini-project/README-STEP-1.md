# Step 1: Initialization and FinOps

> Run commands in PowerShell from the `mini-project` directory. This step sets AWS credentials and Terraform state variables used by later steps.

## Prerequisites and repository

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

## Create a monthly $10 budget alert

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

## Create the Terraform remote-state resources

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

Continue to [Step 2: Terraform foundation](README-STEP-2.md).
