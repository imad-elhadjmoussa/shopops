# Step 6: CloudWatch and serverless incident reporting

> Complete [Steps 2](README-STEP-2.md) and [3](README-STEP-3.md) first so the
> EKS node group and `shopops-incidents` DynamoDB table exist. Step 5 is
> optional for this workflow. Run commands from `mini-project` in PowerShell.

## What this deploys

- One CloudWatch alarm for each running EC2 worker tagged for `eks-shopops`.
  Each alarm fires when average `CPUUtilization` is **greater than 75% for two
  consecutive 5-minute periods** (10 minutes total). EC2 basic monitoring
  provides the required 5-minute metric; no CloudWatch agent is installed.
- A single SNS topic that receives alarm notifications.
- A Python 3.12 Lambda subscribed to the SNS topic. It writes one incident
  item to the existing `shopops-incidents` table and a JSON report to the
  persistent Terraform state bucket under `incident-reports/`.

The Lambda records and reports incidents; it does not restart, scale, or
otherwise automatically remediate EKS nodes.

Run the local handler unit tests from the project directory before deployment:

```powershell
python -m unittest discover -s remediation -p "test_*.py"
```

## Prerequisites and IAM permissions

Start the Learner Lab, refresh AWS CLI credentials, and confirm the account:

```powershell
aws sts get-caller-identity
aws iam get-role --role-name LabRole
kubectl get nodes
aws dynamodb describe-table --table-name shopops-incidents `
  --query "Table.TableStatus" --output text
```

The Lambda uses the existing `LabRole`; this configuration does not create an
IAM role. The role trust policy must allow `lambda.amazonaws.com`. Terraform
also attaches a narrowly scoped inline policy to this shared role for Lambda
logs, `dynamodb:PutItem` on `shopops-incidents`, and `s3:PutObject` under the
`incident-reports/` prefix. The deploying identity needs permission to pass
`LabRole` to Lambda and to manage that inline policy and the Lambda, SNS, and
CloudWatch resources.

Because `LabRole` is shared, the inline permissions are also available to
other services using that role. Learner Lab may deny role-policy changes or
`iam:PassRole`; if so, stop and ask the lab administrator to authorize the
required actions. Do not work around the denial by creating another role.

## Deploy the remediation workflow

The remediation Terraform uses a separate state key so it can be destroyed
before the cluster and its incident table. Its state and incident JSON reports
use the existing account-specific S3 state bucket; reports are kept under a
separate prefix and survive cluster teardown.

```powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET = "shopops-tfstate-$ACCOUNT"

Set-Location .\remediation\terraform
terraform init -backend-config="bucket=$BUCKET"
terraform fmt -check
terraform validate
terraform plan -out tfplan
```

Review the plan. It should include alarms for the running EKS workers, an SNS
topic and subscription, the Lambda function, and a scoped inline policy on
`LabRole`; it must not create an IAM role. If the plan is correct:

```powershell
terraform apply tfplan
terraform output
Set-Location ..\..
```

If Terraform reports that no EKS workers were found, verify the cluster has
running nodes and that they carry the `eks:cluster-name=eks-shopops` tag, then
rerun `terraform plan`.

## Test the alarm-to-report path

A real CPU alarm requires the threshold to be exceeded for 10 minutes. To test
the SNS → Lambda → DynamoDB/S3 path without generating CPU load, force one
currently-OK alarm into `ALARM` state:

```powershell
$ALARM = aws cloudwatch describe-alarms `
  --alarm-name-prefix shopops-eks-node-cpu- `
  --query "MetricAlarms[?StateValue=='OK'] | [0].AlarmName" --output text
if (-not $ALARM -or $ALARM -eq "None") {
  throw "No currently-OK EKS node CPU alarm was found to test."
}

aws cloudwatch set-alarm-state --alarm-name $ALARM `
  --state-value ALARM `
  --state-reason "Testing the ShopOps SNS and Lambda incident workflow"
Start-Sleep -Seconds 15
```

This manual state change tests notification handling; it does not test the CPU
threshold itself. Verify the incident and report:

```powershell
aws dynamodb scan --table-name shopops-incidents --max-items 5

aws s3 ls "s3://$BUCKET/incident-reports/" --recursive
aws logs tail /aws/lambda/shopops-incident-remediation --since 10m
```

The DynamoDB item contains the incident identifiers and S3 object location.
The JSON report includes the alarm state, reason, worker instance ID, and
CloudWatch trigger details. If the item or report is missing, inspect the
Lambda log for `AccessDenied` and check `LabRole` permissions.

**Step 6 deliverable:** show the CloudWatch node CPU alarm, successful SNS
invocation and Lambda log, the incident item in DynamoDB, and its JSON report
in the S3 `incident-reports/` prefix.

## Rebuild after EKS was recreated

The alarms are tied to the current EC2 worker instance IDs. After recreating
the cluster and node group, rerun this section's Terraform plan and apply from
`remediation\terraform`; it will discover the new running worker IDs and
reconcile the alarm resources.

## Clean up

Destroy the remediation stack **before** the main Terraform infrastructure,
because it reads the `shopops-incidents` table and discovers the EKS workers:

```powershell
Set-Location .\remediation\terraform
terraform destroy
Set-Location ..\..
```

This removes the CloudWatch alarms, SNS topic and subscription, Lambda
function, Lambda log group, and the inline policy attached to `LabRole`. JSON
reports remain in the state bucket. The main Terraform destroy removes the
`shopops-incidents` DynamoDB table and its items; the state bucket and report
objects remain. To remove an individual report, use its `reportKey` from
DynamoDB with `aws s3 rm`.
