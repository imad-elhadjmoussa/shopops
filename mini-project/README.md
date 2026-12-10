# ShopOps: Retail Store on Amazon EKS

This project provisions the AWS foundation with Terraform and deploys the AWS
Retail Store sample app to EKS. The guide covers all five steps: initialization
and FinOps, Terraform infrastructure, application deployment, Jenkins CI/CD,
and Prometheus/Grafana monitoring.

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
|-- sandbox/                    # Optional local image/build sandbox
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

## Step 4: Jenkins CI/CD pipeline

Complete Steps 1 to 3 in this README first. Keep the Learner Lab running, and
confirm the EKS nodes are `Ready` and the `retail` application is deployed.
Run the following commands from the `mini-project` directory in PowerShell.

Jenkins uses the EC2 `LabInstanceProfile` for temporary AWS credentials. Its
pipeline builds the UI image, scans it with Trivy, pushes it to ECR, updates the
`ui` Deployment, and waits for its rollout. Kubernetes access uses a
namespace-scoped `jenkins-deployer` ServiceAccount rather than AWS access keys.

### 4.1 Provision Jenkins EC2

Set the current account and your public IP, then configure the Jenkins
Terraform backend. The backend reuses the S3 bucket and DynamoDB lock table
created in Step 1, but has a separate state key.

```powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET = "shopops-tfstate-$ACCOUNT"
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()

Set-Location .\jenkins\terraform
@"
bucket         = "$BUCKET"
key            = "shopops/jenkins.tfstate"
region         = "us-east-1"
dynamodb_table = "shopops-tflock"
"@ | Set-Content -Path backend.hcl -Encoding ascii

terraform init -backend-config="backend.hcl"
terraform apply -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
terraform output
Set-Location ..\..
```

The required `allowed_cidr` restricts SSH and the Jenkins UI to your IP. GitHub
webhook IP ranges are allowed separately. Do not use `0.0.0.0/0`. The
`vockey` key pair is provided by Learner Lab. Wait 5 to 10 minutes for
cloud-init to install Jenkins, Docker, Trivy, kubectl, and AWS CLI.

### 4.2 Unlock Jenkins

Download `labsuser.pem` from **AWS Details** in Learner Lab and store it
outside the repository (for example, in `Downloads`). Restrict access to the
key, then retrieve Jenkins' initial password:

```powershell
$PEM = "$HOME\Downloads\labsuser.pem"
icacls $PEM /inheritance:r
icacls $PEM /grant:r "$($env:USERNAME):(R)"

$JENKINS_URL = terraform -chdir=jenkins/terraform output -raw jenkins_url
$JENKINS_IP = ($JENKINS_URL -replace "http://", "") -replace ":8080", ""
ssh -i $PEM ubuntu@$JENKINS_IP "sudo cat /var/lib/jenkins/secrets/initialAdminPassword"
```

Open the `jenkins_url` from Terraform output in your browser. Enter the
password, install the suggested plugins, and create your Jenkins admin user.
If Jenkins does not respond after 10 minutes, inspect the installation log:

```powershell
ssh -i $PEM ubuntu@$JENKINS_IP "sudo tail -50 /var/log/cloud-init-output.log"
```

### 4.3 Give Jenkins deployment access to EKS

Create the namespace-scoped ServiceAccount, Role, and RoleBinding:

```powershell
kubectl apply -f .\jenkins\k8s-deployer.yaml
```

Create a temporary kubeconfig for that ServiceAccount. The token Secret may
take a short time to populate; wait until `.data.token` is present.

```powershell
$SERVER = aws eks describe-cluster --name eks-shopops --query "cluster.endpoint" --output text
$CA = aws eks describe-cluster --name eks-shopops --query "cluster.certificateAuthority.data" --output text
$TOKEN_B64 = kubectl get secret jenkins-deployer-token -n retail -o jsonpath="{.data.token}"
$TOKEN = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($TOKEN_B64))

@"
apiVersion: v1
kind: Config
clusters:
- name: eks-shopops
  cluster:
    server: $SERVER
    certificate-authority-data: $CA
users:
- name: jenkins-deployer
  user:
    token: $TOKEN
contexts:
- name: jenkins
  context:
    cluster: eks-shopops
    user: jenkins-deployer
    namespace: retail
current-context: jenkins
"@ | Set-Content -Path "$env:TEMP\jenkins-kubeconfig" -Encoding ascii

kubectl --kubeconfig "$env:TEMP\jenkins-kubeconfig" auth can-i patch deployments -n retail
```

Expected: `yes`. In Jenkins, open **Manage Jenkins > Credentials > System >
Global credentials > Add Credentials** and add:

- Kind: **Secret file**
- Select the local file at `$env:TEMP\jenkins-kubeconfig`
- ID: `eks-kubeconfig`

After uploading it, remove the temporary local kubeconfig:

```powershell
Remove-Item "$env:TEMP\jenkins-kubeconfig"
```

The EKS cluster and its ServiceAccount token are recreated with each new lab
cluster. Repeat this step and update the `eks-kubeconfig` credential whenever
you recreate EKS.

### 4.4 Create the Jenkins pipeline

Make sure your GitHub fork is public, or add GitHub credentials in Jenkins so
it can clone the repository. In Jenkins:

1. Select **New Item**, enter `shopops-ui`, choose **Pipeline**, and select **OK**.
2. Under **Build Triggers**, select **GitHub hook trigger for GITScm polling**.
3. Under **Pipeline**, choose **Pipeline script from SCM** and **Git**.
4. Set the repository URL to
   `https://github.com/<YOUR_GITHUB_USERNAME>/shopops.git`, branch to `*/main`,
   and Script Path to `mini-project/jenkins/Jenkinsfile`.
5. Save and click **Build Now** to confirm Jenkins can clone and build.

The pipeline stages are **Build → Trivy Scan → Push to ECR → Deploy to EKS**.
The deployment stage runs `kubectl set image` and waits up to 180 seconds for
the rollout; on failure it rolls back and marks the build failed. Trivy reports
HIGH/CRITICAL findings without failing the build.

### 4.5 Configure and test the GitHub webhook

In your GitHub fork, open **Settings > Webhooks > Add webhook**:

- Payload URL: the Terraform `webhook_url` output (ends with
  `/github-webhook/`)
- Content type: `application/json`
- Events: **Just the push event**

GitHub should show a successful ping. Push a small change under `src/ui` and
confirm a new Jenkins build starts. Verify the deployed image and ECR image:

```powershell
kubectl get deployment ui -n retail `
  -o jsonpath="{.spec.template.spec.containers[0].image}"
aws ecr list-images --repository-name retail-ui
```

**Step 4 deliverable:** show the successful Jenkins stages, Trivy scan output,
ECR image, and the running image in the `ui` Deployment.

## Step 5: Prometheus and Grafana monitoring

Complete Steps 2 and 3 first, and keep the Learner Lab and EKS cluster
running. Run these commands from `mini-project`.

### 5.1 Install Helm (once)

Install Helm if it is not already available, reopen PowerShell, and check it:

```powershell
winget install Helm.Helm
helm version
```

### 5.2 Install kube-prometheus-stack with persistent EBS gp3 storage

Choose a Grafana admin password and keep it out of Git. Apply the `gp3`
StorageClass and install the stack and CrashLoopBackOff alert rule:

```powershell
$GRAFANA_PW = "<choose-a-password>"

kubectl apply -f .\monitoring\storageclass-gp3.yaml
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack `
  -n monitoring --create-namespace -f .\monitoring\values.yaml `
  --set-string "grafana.adminPassword=$GRAFANA_PW" --wait --timeout 10m
kubectl apply -f .\monitoring\crashloop-rule.yaml
```

Wait for the pods and persistent volume claims:

```powershell
kubectl get pods,pvc -n monitoring
kubectl get service monitoring-grafana -n monitoring
```

Expected: pods are `Running`, Prometheus and Grafana claims are `Bound` on
StorageClass `gp3`, and the Grafana Service has an external hostname. If pods
stay `Pending` due to node memory, scale down the unused local DynamoDB
deployment and inspect the pending pod:

```powershell
kubectl scale deployment carts-dynamodb -n retail --replicas=0
kubectl describe pod <pending-pod-name> -n monitoring
```

### 5.3 Import a Kubernetes dashboard

Open `http://<grafana-hostname>` and sign in as `admin` with the password you
chose. Import a dashboard from Grafana.com:

1. Open **Dashboards > New > Import**.
2. Enter dashboard ID `15760` and select **Load**.
3. Select the **Prometheus** data source and select **Import**.

To keep a JSON copy for the project, create its destination folder:

```powershell
New-Item -ItemType Directory -Force .\monitoring\dashboards
```

Then open the dashboard and select **Share > Export > Export for sharing
externally > Save to file**. Save it as
`monitoring/dashboards/kubernetes-views.json`.

### 5.4 Test the CrashLoopBackOff alert

Start a pod that exits repeatedly:

```powershell
kubectl run crash-test -n monitoring --image=busybox --restart=Always -- sh -c "exit 1"
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090
```

Open `http://localhost:9090/alerts`. The `PodCrashLooping` alert should move
from **Pending** to **Firing** after about two minutes. Capture the alert as
evidence, stop port-forwarding with **Ctrl+C**, then remove the test pod:

```powershell
kubectl delete pod crash-test -n monitoring
```

**Step 5 deliverable:** show Prometheus and Grafana running with bound EBS gp3
volumes, the imported dashboard, and the `PodCrashLooping` alert firing.

## Starting a new lab session

1. Start Learner Lab and repeat Steps 2 and 3 to recreate EKS.
2. Start the Jenkins EC2 instance if it is stopped. Its public IP may change;
   retrieve it with:

   ```powershell
   aws ec2 describe-instances --filters "Name=tag:Name,Values=shopops-jenkins" `
     "Name=instance-state-name,Values=running" `
     --query "Reservations[].Instances[].PublicIpAddress" --output text
   ```

3. Update the GitHub webhook URL if Jenkins' IP changed.
4. Repeat Step 4.3 and update the Jenkins `eks-kubeconfig` credential for the
   new cluster.
5. Repeat Step 5.2 if you need monitoring in the new cluster.

If your own public IP changed, update the Jenkins security-group rule by
reapplying Terraform with the new `allowed_cidr` before opening the Jenkins UI:

```powershell
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
Set-Location .\jenkins\terraform
terraform apply -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
Set-Location ..\..
```

## Clean up after the project

Remove monitoring first so its EBS volumes and Grafana load balancer are
deleted:

```powershell
helm uninstall monitoring -n monitoring
kubectl delete pvc --all -n monitoring
kubectl delete namespace monitoring
kubectl delete storageclass gp3
```

Then follow the Step 2 Terraform cleanup instructions to remove EKS and the
application load balancer. To remove the Jenkins instance and its separate
Terraform state:

```powershell
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
Set-Location .\jenkins\terraform
terraform destroy -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
Set-Location ..\..
```

The remote-state S3 bucket and DynamoDB lock table are not removed by these
commands. Verify no unattached EBS volumes or leftover load balancers remain.