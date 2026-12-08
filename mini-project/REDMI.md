# ShopOps: Retail Store on Amazon EKS (AWS Academy Learner Lab)

Automated deployment of the AWS Retail Store sample app (ui, catalog, cart, orders, checkout) on Amazon EKS, with Terraform, Jenkins CI/CD, Prometheus/Grafana and a serverless incident pipeline.

Reference app: https://github.com/aws-containers/retail-store-sample-app

> All commands are **PowerShell on Windows**. Run them from the repository root unless stated otherwise.

---

## 1. Repository layout

```
shopops/
├── terraform/          # VPC, EKS, ECR, DynamoDB (+ Jenkins EC2 in Step 4)
│   ├── versions.tf     # provider + S3 backend (bucket passed at init)
│   ├── variables.tf
│   ├── vpc.tf          # 2 public subnets, IGW, no NAT Gateway
│   ├── eks.tf          # cluster, launch template (IMDS hop limit 2), node group, EBS CSI add-on
│   ├── access.tf       # EKS access entry for the voclabs role
│   ├── ecr.tf          # one ECR repo per microservice
│   ├── dynamodb.tf     # shopops-carts, shopops-incidents
│   └── outputs.tf
├── scripts/
│   ├── verify-infra.ps1   # PASS/FAIL health check of the whole platform
│   └── ebs-test.yaml      # gp3 volume test used by verify-infra.ps1
├── Jenkinsfile         # (Step 4)
└── README.md
```

---

## 2. What is permanent and what is rebuilt

The Learner Lab budget is limited, and an EKS cluster bills by the hour even when you are not using it. So the platform is **destroyed at the end of every work session and rebuilt at the start of the next one**.

| Kept between sessions (never destroy) | Rebuilt every session |
|---|---|
| S3 bucket `shopops-tfstate-<ACCOUNT_ID>` (Terraform state) | VPC, subnets, internet gateway |
| DynamoDB table `shopops-tf-lock` | EKS cluster and node group |
| GitHub repository (all code) | EBS CSI add-on |
| Budget alert | ECR repos (images are lost) |
| | DynamoDB `shopops-carts` and `shopops-incidents` (data is lost) |
| | Everything deployed on Kubernetes |

The state bucket and lock table are created **by hand in Step 1**, not by Terraform. This is deliberate: `terraform destroy` must never delete its own state.

Rebuild time is about 15 minutes. Destroy time is about 10 minutes.

---

## 3. One-time setup (done once)

See Step 1 of the project. In short:

1. Install tools: `winget install Git.Git Amazon.AWSCLI Hashicorp.Terraform Kubernetes.kubectl Helm.Helm Docker.DockerDesktop`
2. Fork the reference repo as `shopops` and clone it.
3. Create the budget alert.
4. Create the Terraform state bucket (versioned, public access blocked) and the `shopops-tf-lock` table.

If your Learner Lab is ever assigned a **different AWS account** (new course or reset), repeat this section: the bucket name contains the account ID.

---

## 4. Start-of-session workflow (rebuild)

### 4.1 Start the lab and load credentials

1. AWS Academy: open **Learner Lab** and click **Start Lab**. Wait for the green dot.
2. Click **AWS Details**, then **AWS CLI: Show**, and copy the three values.
3. Replace the contents of `~\.aws\credentials`:

```powershell
notepad $HOME\.aws\credentials
```

```ini
[default]
aws_access_key_id=ASIA...
aws_secret_access_key=...
aws_session_token=...
```

These credentials **expire when the session ends** (about 4 h). Never commit them.

4. Verify:

```powershell
aws sts get-caller-identity
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET  = "shopops-tfstate-$ACCOUNT"
```

### 4.2 Check the state backend still exists

```powershell
aws s3 ls "s3://$BUCKET/"
aws dynamodb describe-table --table-name shopops-tf-lock --query "Table.TableStatus"
```

Both must succeed. If not, redo Section 3.

### 4.3 Check the EKS version is still in standard support

```powershell
aws eks describe-cluster-versions --query "clusterVersions[].[clusterVersion,status]" --output table
```

`cluster_version` in `terraform/variables.tf` (currently **1.36**) must show `STANDARD_SUPPORT`. If not, change it to one that does. Extended support costs extra, and the cluster is created with `support_type = "STANDARD"`, so an unsupported version makes creation fail.

### 4.4 Build the infrastructure

```powershell
cd terraform
terraform init -backend-config="bucket=$BUCKET"
terraform plan -out tfplan
terraform apply tfplan
cd ..
```

Expected: about 25 resources, 12 to 15 minutes.

### 4.5 Connect kubectl

The cluster endpoint changes on every rebuild, so always regenerate the kubeconfig:

```powershell
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl get nodes
```

You should see 2 `Ready` nodes. `voclabs` gets cluster admin rights from `access.tf`.

### 4.6 Verify the platform

```powershell
powershell -ExecutionPolicy Bypass -File scripts\verify-infra.ps1
```

Everything must show `[PASS]` before deploying anything.

### 4.7 Redeploy the application and tools

Run these in order. Details are in the matching step of the project.

| Order | Action | Project step |
|---|---|---|
| 1 | Deploy the 5 microservices into namespace `retail` and point `cart` at DynamoDB | Step 3 |
| 2 | Rebuild the Jenkins EC2 instance (created by Terraform) and rerun the pipeline to push images to the new ECR repos | Step 4 |
| 3 | Reinstall `kube-prometheus-stack` with the `gp3` StorageClass | Step 5 |
| 4 | Recreate the CloudWatch alarm, SNS topic and Lambda | Step 6 |

> Steps 3 to 6 are filled in as the project progresses.

---

## 5. End-of-session workflow (destroy)

**Always do this before closing the lab.** Resources keep billing after the session ends.

### 5.1 Remove everything Kubernetes created in AWS

Kubernetes creates AWS resources that Terraform does not know about: load balancers (from `Service type=LoadBalancer`) and EBS volumes (from PVCs). If they are left behind, `terraform destroy` hangs on the VPC and they keep costing money.

```powershell
kubectl delete svc --all -n retail
helm uninstall monitoring -n monitoring
kubectl delete pvc --all -n monitoring
kubectl delete pvc --all -n retail
```

Wait about 2 minutes for the load balancers to disappear, then check:

```powershell
aws elbv2 describe-load-balancers --query "LoadBalancers[].LoadBalancerName"
aws elb describe-load-balancers --query "LoadBalancerDescriptions[].LoadBalancerName"
aws ec2 describe-volumes --filters "Name=status,Values=available" --query "Volumes[].VolumeId"
```

All three must return `[]`.

### 5.2 Destroy the Terraform infrastructure

```powershell
cd terraform
terraform destroy -auto-approve
cd ..
```

This deletes the cluster, nodes, VPC, ECR repos (with their images) and the two DynamoDB tables (with their data). The state bucket and lock table stay.

### 5.3 Verify nothing is left

```powershell
aws eks list-clusters
aws ec2 describe-instances --filters "Name=instance-state-name,Values=running" --query "length(Reservations[].Instances[])"
aws ec2 describe-nat-gateways --filter "Name=state,Values=available,pending" --query "NatGateways[].NatGatewayId"
aws ec2 describe-volumes --query "Volumes[].VolumeId"
aws ecr describe-repositories --query "repositories[].repositoryName"
aws dynamodb list-tables
```

Expected:
- `aws eks list-clusters`: `"clusters": []`
- running instances: `0`
- NAT gateways, volumes and ECR repos: `[]`
- DynamoDB tables: only `shopops-tf-lock`

### 5.4 Commit your work

```powershell
git add .
git commit -m "Session work"
git push origin main
```

Never commit `.aws/`, `*.tfstate`, `*.tfvars` or `tfplan` (already in `.gitignore`).

---

## 6. If a session ends unexpectedly

If the lab timer runs out or credentials expire before you clean up:

1. Start the lab again. Resources created in the previous session normally still exist.
2. Load the new credentials (Section 4.1).
3. Run the destroy workflow (Section 5) as usual.

---

## 7. Design decisions for the Learner Lab

| Decision | Reason |
|---|---|
| Reuse `LabRole` for the cluster and nodes | Learner Lab forbids creating IAM roles |
| Public subnets, no NAT Gateway | A NAT Gateway costs about $35/month |
| Launch template with IMDS hop limit 2 | The EBS CSI driver pods read credentials from the node's metadata service. The default hop limit of 1 blocks them and the add-on never becomes `ACTIVE` |
| Access entry for `voclabs` in Terraform | The cluster creator does not get admin access automatically in this environment. The role ARN is built from the account ID because `iam:GetRole` on `voclabs` is explicitly denied |
| `upgrade_policy = STANDARD` | Avoids paid extended-support charges |
| AZs pinned to `us-east-1a` and `us-east-1b` | `us-east-1e` does not support the EKS control plane |
| `force_delete = true` on ECR repos | Lets `terraform destroy` remove repos that still contain images |

---

## 8. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `ExpiredToken` or `InvalidClientTokenId` | The session expired. Restart the lab and redo Section 4.1 |
| `no such host`, `i/o timeout`, `TLS handshake timeout` | Local DNS or network problem. Run `ipconfig /flushdns`, set DNS to 8.8.8.8 and 1.1.1.1, or use a phone hotspot |
| `the server has asked for the client to provide credentials` | Your role is missing from the cluster access list. Check `aws eks list-access-entries --cluster-name eks-shopops` |
| Terraform: `access entry already exists` on a fresh cluster | Import it: `terraform import aws_eks_access_entry.voclabs "eks-shopops:arn:aws:iam::<ACCOUNT_ID>:role/voclabs"` and the matching `aws_eks_access_policy_association.voclabs_admin` |
| `Kubernetes version ... only supported under extended support` | Pick a `STANDARD_SUPPORT` version (Section 4.3) |
| `ebs-csi-controller` in `CrashLoopBackOff`, logs say `no EC2 IMDS role found` | IMDS hop limit is 1. The launch template in `eks.tf` fixes it. Emergency patch: `aws ec2 modify-instance-metadata-options --instance-id <ID> --http-put-response-hop-limit 2 --http-endpoint enabled`, then `kubectl rollout restart deployment/ebs-csi-controller -n kube-system` |
| `iam:GetRole ... explicit deny` | Do not use `data "aws_iam_role"` for `voclabs`. `LabRole` is readable, `voclabs` is not |
| State lock error after a crash | `terraform force-unlock <LOCK_ID>` |
| `terraform destroy` hangs on the VPC or subnets | A load balancer or ENI from Kubernetes is still there. Redo Section 5.1 |
| Warning: `dynamodb_table` is deprecated | Harmless. The lock table still works |

---

## 9. Cost control checklist

- [ ] No cluster running when you are not working
- [ ] No NAT Gateway
- [ ] No load balancers left after destroy
- [ ] No `available` (unattached) EBS volumes
- [ ] Budget alert active, or the Learner Lab credit counter checked at the start and end of each session