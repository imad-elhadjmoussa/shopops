# ShopOps: Retail Store on Amazon EKS

This project provisions the AWS foundation with Terraform and deploys the AWS
Retail Store sample app to EKS. The guides cover initialization and FinOps,
Terraform infrastructure, application deployment, Jenkins CI/CD,
Prometheus/Grafana monitoring, and CloudWatch incident reporting.

Reference application: <https://github.com/aws-containers/retail-store-sample-app>

> Commands use PowerShell on Windows. Run them from this project directory
> unless a command first changes directory.

## Project layout

```text
mini-project/
|-- terraform/                  # VPC, EKS, ECR, DynamoDB, remote state config
|-- jenkins/
|   |-- terraform/              # Jenkins EC2, security group, and user-data
|   |-- Jenkinsfile             # Build, scan, push to ECR, deploy to EKS
|   `-- k8s-deployer.yaml       # Namespace-scoped deployment permissions
|-- k8s/
|   |-- retail-store.yaml       # Unified upstream sample-app manifest
|   |-- cart-dynamodb-patch.json
|   `-- ui-lb-patch.json
|-- monitoring/
|   |-- values.yaml             # kube-prometheus-stack and persistent volumes
|   |-- storageclass-gp3.yaml   # EBS gp3 StorageClass
|   `-- crashloop-rule.yaml     # CrashLoopBackOff alert
|-- remediation/
|   |-- handler.py              # SNS-to-DynamoDB/S3 incident handler
|   `-- terraform/              # CloudWatch alarms, SNS, Lambda
|-- sandbox/                    # Optional local image/build sandbox
|-- scripts/
|   |-- verify-infra.ps1
|   |-- ebs-test.yaml
|   `-- cleanup.sh              # Legacy PowerShell content; do not run as Bash
|-- .gitignore
|-- README.md                   # Overview and guide index
|-- README-STEP-1.md            # Initialization and FinOps
|-- README-STEP-2.md            # Terraform foundation
|-- README-STEP-3.md            # Application deployment
|-- README-STEP-4.md            # Jenkins CI/CD
|-- README-STEP-5.md            # Prometheus and Grafana
|-- README-STEP-6.md            # CloudWatch and serverless incident reporting
|-- README-STEP-7.md            # HPA, rollout/rollback, cleanup
`-- POSTMORTEM.md               # Blameless post-mortem (1 page)
```

## Important cost and safety notes

- An AWS budget is an alert, not a spending limit. Learner Lab permissions may
  prevent creating a Budgets alert; keep checking the lab credit indicator.
- EKS control planes, EC2 worker nodes, public load balancers, ECR storage, and
  data transfer may incur charges. Destroy the cluster when finished.
- The VPC intentionally has two public subnets and no NAT Gateway to reduce
  cost. The EKS endpoint is public.
- CloudWatch alarms, Lambda invocations, SNS notifications, and S3 storage may
  incur charges. Incident JSON reports are written under
  `incident-reports/` in the persistent state bucket and survive cluster
  teardown; the `shopops-incidents` DynamoDB table and its items do not.
- Terraform destroy removes the EKS/VPC resources, ECR repositories, and the
  application DynamoDB tables (including their data). It does not remove the
  remote-state bucket or its lock table.
- Do not commit AWS credentials, Terraform state/plans, or local variable files.
  The root `.gitignore` excludes these.

## Step-by-step guides

1. [Step 1: Initialization and FinOps](README-STEP-1.md)
2. [Step 2: Terraform foundation](README-STEP-2.md)
3. [Step 3: Deploy the retail app](README-STEP-3.md)
4. [Step 4: Jenkins CI/CD pipeline](README-STEP-4.md)
5. [Step 5: Prometheus and Grafana monitoring](README-STEP-5.md)
6. [Step 6: CloudWatch and serverless incident reporting](README-STEP-6.md)
7. [Step 7: HPA resilience and FinOps cleanup](README-STEP-7.md)

Complete the guides in order. Run commands from the `mini-project` directory
in PowerShell unless a step says otherwise. Keep the Learner Lab active while
provisioning or using AWS resources.
