# Step 4: Jenkins CI/CD for the UI

> Complete [Step 1](README-STEP-1.md), [Step 2](README-STEP-2.md), and
> [Step 3](README-STEP-3.md) first. Keep the Learner Lab and EKS cluster
> running for the whole deployment test. Run commands in PowerShell from the
> `mini-project` directory unless a command changes directory.

## What this pipeline does

The Jenkins pipeline in `jenkins/Jenkinsfile` builds only the UI image, scans
it with Trivy, pushes it to the `retail-ui` ECR repository, then updates the
`ui` Deployment in namespace `retail`. If the rollout fails, Jenkins rolls
back the Deployment and marks the build as failed.

Jenkins uses the EC2 `LabInstanceProfile` for AWS access and a
namespace-scoped Kubernetes ServiceAccount for deployment access. Do not put
AWS access keys or the Kubernetes token in the Jenkinsfile or Git repository.

**Step 4 deliverable:** a successful Jenkins build showing Build, Trivy Scan,
Push to ECR, and Deploy to EKS, with the new image running in the `ui`
Deployment.

## Resume an existing Jenkins setup (no reinstall)

Use this path if the Jenkins EC2 instance was **stopped**, not terminated, and
its initial setup and `shopops-ui` pipeline job already exist. Stopping EKS
does not stop Jenkins; destroying EKS does not delete the separate Jenkins EC2
instance or its Terraform state.

Start the Learner Lab, refresh your local AWS CLI credentials, and confirm
which account is active:

```powershell
aws sts get-caller-identity
```

### Choose the EKS situation first

| What happened after your last session? | What to do |
|---|---|
| EKS was left running | Skip infrastructure restoration. Confirm the cluster and `retail` app are healthy, then continue with **Resume the existing Jenkins server** below. |
| EKS was destroyed with `terraform destroy` | Follow [Step 2](README-STEP-2.md) to recreate EKS and [Step 3](README-STEP-3.md) to redeploy the app. Do not destroy `jenkins/terraform`; it has a separate state key. Then continue below. |

When EKS is recreated, its endpoint and ServiceAccount token change. After
Jenkins is available, repeat [Step 4.3](#43-grant-jenkins-least-privilege-access-to-eks)
and replace the Jenkins `eks-kubeconfig` credential. If EKS was not recreated,
the existing credential normally remains valid and does not need replacing.

### Resume the existing Jenkins server

Start the existing Jenkins EC2 instance if it is stopped. This does not
reinstall Jenkins or recreate the pipeline:

```powershell
$JENKINS_INSTANCE_ID = aws ec2 describe-instances `
  --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=stopped" `
  --query "Reservations[].Instances[].InstanceId" --output text

if ($JENKINS_INSTANCE_ID -and $JENKINS_INSTANCE_ID -ne "None") {
  aws ec2 start-instances --instance-ids $JENKINS_INSTANCE_ID
  aws ec2 wait instance-running --instance-ids $JENKINS_INSTANCE_ID
} else {
  $JENKINS_INSTANCE_ID = aws ec2 describe-instances `
    --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=running" `
    --query "Reservations[].Instances[].InstanceId" --output text
}

if (-not $JENKINS_INSTANCE_ID -or $JENKINS_INSTANCE_ID -eq "None") {
  throw "No existing running or stopped Jenkins instance found."
}

aws ec2 wait instance-status-ok --instance-ids $JENKINS_INSTANCE_ID
$JENKINS_IP = aws ec2 describe-instances --instance-ids $JENKINS_INSTANCE_ID `
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text
Write-Output "Jenkins: http://${JENKINS_IP}:8080"
Write-Output "Webhook: http://${JENKINS_IP}:8080/github-webhook/"
```

Allow a few minutes after EC2 status checks pass for Jenkins to start. Open
the printed Jenkins URL. If its public IP changed, update the existing GitHub
webhook to the printed URL.

If your own public IP changed, update the Jenkins security-group CIDR so you
can access port 8080. Run this from the `mini-project` directory:

```powershell
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
terraform -chdir=jenkins/terraform apply `
  -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
```

If EKS was recreated, now repeat Step 4.3 and replace `eks-kubeconfig` in
Jenkins. Confirm the cluster and app are ready:

```powershell
kubectl get nodes
kubectl get deployment ui -n retail
```

Finally, open the existing `shopops-ui` job and select **Build Now**, or push
a change to `src/ui` after confirming the webhook uses the current Jenkins
IP. You do not need to recreate the pipeline. Verify the deployed image:

```powershell
kubectl get deployment ui -n retail `
  -o jsonpath="{.spec.template.spec.containers[0].image}"
aws ecr list-images --repository-name retail-ui --region us-east-1
```

A normal stop/start should **not** show the Jenkins first-time setup or unlock
wizard again. If it does, do not continue the wizard yet: verify that you
opened the URL for the original instance and that the instance was stopped,
not terminated and replaced. A new instance or empty `/var/lib/jenkins` means
Jenkins cannot see the previous installation data.

If the EC2 instance was **terminated** rather than stopped, this resume path
does not apply. Its Jenkins installation and job may have been deleted with
the root volume; check for a backup before using the first-time setup below.

## 4.1 Check prerequisites and provision Jenkins

Confirm the lab credentials are active, EKS is running, and the UI is deployed:

```powershell
aws sts get-caller-identity
kubectl get nodes
kubectl get deployment ui -n retail
```

Find your current public IPv4 address and prepare the separate Jenkins
Terraform state backend. This uses the same state bucket and lock table as the
main infrastructure, but a different state key:

```powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$BUCKET = "shopops-tfstate-$ACCOUNT"
$REGION = "us-east-1"
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()

Set-Location .\jenkins\terraform
@"
bucket         = "$BUCKET"
key            = "shopops/jenkins.tfstate"
region         = "$REGION"
dynamodb_table = "shopops-tflock"
"@ | Set-Content -Path backend.hcl -Encoding ascii

terraform init -backend-config="backend.hcl"
terraform fmt -check
terraform validate
terraform plan -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
```

Review the plan, then provision the instance:

```powershell
terraform apply -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
terraform output
Set-Location ..\..
```

The security group allows SSH and the Jenkins UI only from your current IP;
GitHub webhook traffic is allowed separately. Do not open these ports to
`0.0.0.0/0`. The instance uses the existing `vockey` key pair and
`LabInstanceProfile`; Terraform does not create an IAM role. Wait about 5–10
minutes for `jenkins/terraform/user-data.sh` to install Jenkins, Docker,
Trivy, kubectl, and AWS CLI.

## 4.2 Unlock Jenkins and finish initial setup

Download `labsuser.pem` from **AWS Details** in Learner Lab and store it
outside the repository, for example in `Downloads`. Restrict access to the
private key:

```powershell
$PEM = "$HOME\Downloads\labsuser.pem"
icacls $PEM /inheritance:r
icacls $PEM /grant:r "$($env:USERNAME):(R)"
```

Find the instance IP and retrieve its initial administrator password:

```powershell
$JENKINS_INSTANCE_ID = aws ec2 describe-instances `
  --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=running" `
  --query "Reservations[].Instances[].InstanceId" --output text
if ([string]::IsNullOrWhiteSpace($JENKINS_INSTANCE_ID) -or $JENKINS_INSTANCE_ID -eq "None") {
  throw "No running Jenkins instance found."
}

$JENKINS_IP = aws ec2 describe-instances --instance-ids $JENKINS_INSTANCE_ID `
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text
$JENKINS_URL = "http://${JENKINS_IP}:8080"
$WEBHOOK_URL = "$JENKINS_URL/github-webhook/"
Write-Output "Jenkins: $JENKINS_URL"
Write-Output "Webhook: $WEBHOOK_URL"

ssh -i $PEM ubuntu@$JENKINS_IP "sudo cat /var/lib/jenkins/secrets/initialAdminPassword"
```

Open the Jenkins URL, enter the password, install the suggested plugins, and
create an administrator account. Keep Jenkins accessible only from trusted
networks; this lab setup uses HTTP and is not suitable for production.

If Jenkins is not ready after 10 minutes, inspect the installation log:

```powershell
ssh -i $PEM ubuntu@$JENKINS_IP "sudo tail -100 /var/log/cloud-init-output.log"
```

## 4.3 Grant Jenkins least-privilege access to EKS

Apply the namespace-scoped ServiceAccount, Role, RoleBinding, and token Secret:

```powershell
kubectl apply -f .\jenkins\k8s-deployer.yaml
```

Create a temporary kubeconfig using the ServiceAccount token. The token Secret
may take a few seconds to populate. This file is sensitive: do not commit it or
paste its contents into chat.

```powershell
$SERVER = aws eks describe-cluster --name eks-shopops `
  --query "cluster.endpoint" --output text
$CA = aws eks describe-cluster --name eks-shopops `
  --query "cluster.certificateAuthority.data" --output text
$TOKEN_B64 = kubectl get secret jenkins-deployer-token -n retail `
  -o jsonpath="{.data.token}"
if ([string]::IsNullOrWhiteSpace($TOKEN_B64)) {
  throw "The jenkins-deployer token is not ready. Wait briefly and retry."
}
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

kubectl --kubeconfig "$env:TEMP\jenkins-kubeconfig" `
  auth can-i patch deployments -n retail
```

Expected: `yes`. In Jenkins, add the kubeconfig under **Manage Jenkins >
Credentials > System > Global credentials > Add Credentials**:

- Kind: **Secret file**
- File: `$env:TEMP\jenkins-kubeconfig`
- ID: `eks-kubeconfig`

After confirming the credential was saved, remove the local temporary file:

```powershell
Remove-Item "$env:TEMP\jenkins-kubeconfig"
```

The ServiceAccount token and kubeconfig are specific to this EKS cluster.
Repeat this section and update the Jenkins `eks-kubeconfig` credential if you
recreate the cluster.

## 4.4 Create and run the Jenkins pipeline

In Jenkins:

1. Select **New Item**, name it `shopops-ui`, choose **Pipeline**, then select
   **OK**.
2. Under **Build Triggers**, enable **GitHub hook trigger for GITScm polling**.
3. Under **Pipeline**, select **Pipeline script from SCM**, then **Git**.
4. Set the repository URL to
   `https://github.com/<YOUR_GITHUB_USERNAME>/shopops.git`, the branch to
   `*/main`, and **Script Path** to `mini-project/jenkins/Jenkinsfile`.
5. Save, then select **Build Now** to test checkout and the pipeline.

The repository must contain the upstream `src/ui` build context at its root.
The Jenkinsfile builds `src/ui`; the pipeline script path is separate from the
Docker build context. If your fork uses another default branch, select that
branch instead of `main`.

The pipeline scans for HIGH/CRITICAL vulnerabilities but currently uses
Trivy's `--exit-code 0`, so findings are reported without failing the build.

## 4.5 Configure and verify the GitHub webhook

In your fork, open **Settings > Webhooks > Add webhook**:

- **Payload URL:** use the current `$WEBHOOK_URL` from Step 4.2. It must end
  with `/github-webhook/`.
- **Content type:** `application/json`
- **Events:** **Just the push event**

GitHub should report a successful ping. To test a push-triggered build with a
visible UI change, edit the homepage heading:

1. From `mini-project`, move to the repository root. This is where `src` and
   `.git` are located:

   ```powershell
   Set-Location ..
   ```

2. Open `src/ui/src/main/resources/templates/home.html` and append a
   temporary marker such as `- CI/CD test 1` to the hero `<h1>` text. Save the
   file.
3. Check and commit only that UI file, then push to the branch configured in
   the Jenkins pipeline (the example job uses `main`):

   ```powershell
   git status --short
   git diff -- src/ui/src/main/resources/templates/home.html
   git add src/ui/src/main/resources/templates/home.html
   git commit -m "test: trigger UI deployment pipeline"
   git push origin main
   ```

   If your Jenkins job is configured for a different branch, push to that
   branch instead. The push should create a new build for `shopops-ui`; do not
   click **Build Now** when specifically testing the webhook.
4. In GitHub, check **Settings > Webhooks > Recent Deliveries** for a
   successful push delivery. In Jenkins, open the triggered build and confirm
   the **Build**, **Trivy Scan**, **Push to ECR**, and **Deploy to EKS** stages
   complete.
5. Confirm the new image tag is deployed and refresh the storefront with
   **Ctrl+F5** to see the marker:

   ```powershell
   kubectl get deployment ui -n retail `
     -o jsonpath="{.spec.template.spec.containers[0].image}"
   aws ecr list-images --repository-name retail-ui --region $REGION
   ```

After confirming the test, you may remove the marker and push that change too;
it will trigger another normal pipeline run.

If Jenkins is stopped and restarted, its public IP may change. Recalculate the
current Jenkins and webhook URLs and update the GitHub webhook.

## Pause and resume Jenkins

Stop Jenkins when it is not being used to reduce EC2 compute charges. Its EBS
root volume may still incur storage charges. Stopping Jenkins does **not** stop
EKS, its worker nodes, the UI load balancer, or monitoring resources.

Stop the instance:

```powershell
$JENKINS_INSTANCE_ID = aws ec2 describe-instances `
  --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=running" `
  --query "Reservations[].Instances[].InstanceId" --output text
if ([string]::IsNullOrWhiteSpace($JENKINS_INSTANCE_ID) -or $JENKINS_INSTANCE_ID -eq "None") {
  throw "No running Jenkins instance found."
}
aws ec2 stop-instances --instance-ids $JENKINS_INSTANCE_ID
aws ec2 wait instance-stopped --instance-ids $JENKINS_INSTANCE_ID
```

Resume a stopped instance:

```powershell
$JENKINS_INSTANCE_ID = aws ec2 describe-instances `
  --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=stopped" `
  --query "Reservations[].Instances[].InstanceId" --output text
if ([string]::IsNullOrWhiteSpace($JENKINS_INSTANCE_ID) -or $JENKINS_INSTANCE_ID -eq "None") {
  throw "No stopped Jenkins instance found."
}
aws ec2 start-instances --instance-ids $JENKINS_INSTANCE_ID
aws ec2 wait instance-running --instance-ids $JENKINS_INSTANCE_ID
aws ec2 wait instance-status-ok --instance-ids $JENKINS_INSTANCE_ID
$JENKINS_IP = aws ec2 describe-instances --instance-ids $JENKINS_INSTANCE_ID `
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text
Write-Output "Open Jenkins at http://${JENKINS_IP}:8080"
Write-Output "Update the GitHub webhook to http://${JENKINS_IP}:8080/github-webhook/"
```

Allow a few minutes for Jenkins to start after the EC2 status checks pass.
Use the newly printed IP; the public IPv4 address can change after a
stop/start.

If your own public IP changed, update the allowed CIDR from the project root:

```powershell
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
terraform -chdir=jenkins/terraform apply `
  -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
```

## Troubleshooting

| Symptom | Check or action |
|---|---|
| Terraform cannot lock Jenkins state | Confirm `shopops-tflock` exists in `us-east-1`; Jenkins state uses `shopops/jenkins.tfstate`. |
| Terraform cannot find a default VPC/subnet | The Jenkins Terraform configuration uses the account's default VPC. Confirm one exists in `us-east-1`. |
| SSH times out | Confirm the instance is running, wait for status checks, refresh its public IP, and update `allowed_cidr` if your IP changed. |
| Old Jenkins URL no longer loads after restart | EC2 may have assigned a different public IP. Retrieve the current IP from the running instance and use `http://<current-ip>:8080`; update the GitHub webhook URL too. |
| Jenkins UI times out at the current URL | Check EC2 status checks and confirm the security group allows your current public IP on port 8080. If your IP changed, update `allowed_cidr` as shown above. |
| Jenkins UI refuses the connection after status checks pass | Connect over SSH and check `sudo systemctl status jenkins --no-pager` and `sudo journalctl -u jenkins -n 80 --no-pager`. |
| Jenkins shows the first-time setup/unlock wizard again | Verify the EC2 instance ID and root EBS volume are the existing ones. Stop/start preserves the disk; termination or a replacement instance may have created an empty Jenkins home. Do not complete setup until you confirm which instance you opened. |
| Pipeline cannot push to ECR | Confirm the instance profile is `LabInstanceProfile` and its `LabRole` permissions allow ECR authentication and image push. |
| Pipeline cannot update the Deployment | Confirm the Jenkins `eks-kubeconfig` credential is a Secret file from the current cluster and `jenkins-deployer` can patch Deployments in `retail`. |
| GitHub push does not start a build | Check the webhook URL uses the current public IP and `/github-webhook/`, the GitHub ping succeeds, and the Jenkins build trigger is enabled. |
| UI rollout fails | Review Jenkins console output and `kubectl describe deployment ui -n retail`; Jenkins rolls back when rollout status fails. |

When finished with the project, remove Jenkins with the `terraform destroy`
workflow in [Step 5 cleanup](README-STEP-5.md#clean-up-after-the-project).
Continue to [Step 5: Prometheus and Grafana monitoring](README-STEP-5.md).
