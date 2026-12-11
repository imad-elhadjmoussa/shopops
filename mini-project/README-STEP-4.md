# Step 4: Jenkins CI/CD pipeline

> Complete [Steps 1](README-STEP-1.md), [2](README-STEP-2.md), and
> [3](README-STEP-3.md) in the same Learner Lab session first. Confirm the EKS
> nodes are `Ready` and the `retail` application is deployed.

Jenkins uses the EC2 `LabInstanceProfile` for temporary AWS credentials. Its
pipeline builds the UI image, scans it with Trivy, pushes it to ECR, updates the
`ui` Deployment, and waits for its rollout. Kubernetes access uses a
namespace-scoped `jenkins-deployer` ServiceAccount rather than AWS access keys.

## 4.1 Provision Jenkins EC2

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

## 4.2 Unlock Jenkins

Complete these steps in order:

1. Download `labsuser.pem` from **AWS Details** in Learner Lab and store it
   outside the repository (for example, in `Downloads`).
2. Restrict access to the key, get the instance's current public IP, and
   retrieve the initial password. Use the current IP because it can change
   after stopping and restarting the instance:

   ```powershell
   $PEM = "$HOME\Downloads\labsuser.pem"
   icacls $PEM /inheritance:r
   icacls $PEM /grant:r "$($env:USERNAME):(R)"

   $JENKINS_INSTANCE_ID = aws ec2 describe-instances `
     --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=running" `
     --query "Reservations[].Instances[].InstanceId" --output text
   if ([string]::IsNullOrWhiteSpace($JENKINS_INSTANCE_ID) -or $JENKINS_INSTANCE_ID -eq "None") {
     throw "No running Jenkins instance found. Start it using the resume instructions below."
   }
   $JENKINS_IP = aws ec2 describe-instances --instance-ids $JENKINS_INSTANCE_ID `
     --query "Reservations[0].Instances[0].PublicIpAddress" --output text
   $JENKINS_URL = "http://${JENKINS_IP}:8080"
   $WEBHOOK_URL = "http://${JENKINS_IP}:8080/github-webhook/"
   Write-Output "Open Jenkins at $JENKINS_URL"
   Write-Output "GitHub webhook URL: $WEBHOOK_URL"
   ssh -i $PEM ubuntu@$JENKINS_IP "sudo cat /var/lib/jenkins/secrets/initialAdminPassword"
   ```

3. Open the printed Jenkins URL in your browser. Enter the password shown in
   PowerShell, choose **Install suggested plugins**, and create your Jenkins
   admin user. When the Jenkins dashboard appears, continue to Step 4.3.

If SSH reports `Connection timed out`, confirm the instance is running, wait
for its status checks, and refresh its public IP. The public IP can change after
stopping and starting the instance:

```powershell
$JENKINS_INSTANCE_ID = aws ec2 describe-instances `
  --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=running" `
  --query "Reservations[].Instances[].InstanceId" --output text
if ([string]::IsNullOrWhiteSpace($JENKINS_INSTANCE_ID) -or $JENKINS_INSTANCE_ID -eq "None") {
  throw "No running Jenkins instance found."
}
aws ec2 wait instance-status-ok --instance-ids $JENKINS_INSTANCE_ID
$JENKINS_IP = aws ec2 describe-instances --instance-ids $JENKINS_INSTANCE_ID `
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text
Write-Output "Current Jenkins IP: $JENKINS_IP"
```

If SSH still times out, your current public IP may not be allowed by the
Jenkins security group. Update `allowed_cidr` from the project directory:

```powershell
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
terraform -chdir=jenkins/terraform apply -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
```

Then retry SSH. If Jenkins still does not respond after 10 minutes, inspect
the installation log:

```powershell
ssh -i $PEM ubuntu@$JENKINS_IP "sudo tail -50 /var/log/cloud-init-output.log"
```

## 4.3 Give Jenkins deployment access to EKS

Apply the namespace-scoped ServiceAccount, Role, RoleBinding, and token Secret:

```powershell
kubectl apply -f .\jenkins\k8s-deployer.yaml
```

The token Secret is populated asynchronously. If the Secret is missing, apply
the manifest above; if its token is not populated yet, wait a few seconds and
rerun the kubeconfig commands below. The commands stop with a clear error
instead of creating a kubeconfig with an empty token.

```powershell
$SERVER = aws eks describe-cluster --name eks-shopops --query "cluster.endpoint" --output text
$CA = aws eks describe-cluster --name eks-shopops --query "cluster.certificateAuthority.data" --output text
$TOKEN_B64 = kubectl get secret jenkins-deployer-token -n retail -o jsonpath="{.data.token}"
if ([string]::IsNullOrWhiteSpace($TOKEN_B64)) {
  throw "The jenkins-deployer-token Secret is missing or its token is not ready. Apply the manifest and retry."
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

## 4.4 Create the Jenkins pipeline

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

## 4.5 Configure and test the GitHub webhook

In your GitHub fork, open **Settings > Webhooks > Add webhook**:

- Payload URL: paste the **GitHub webhook URL** printed in Step 4.2; it ends
  with `/github-webhook/`. If Jenkins was stopped and restarted, use the URL
  generated from its current public IP.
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

## Resume Jenkins after stopping the EC2 instance

Start the Learner Lab session and configure AWS CLI credentials first. Then
start the stopped Jenkins instance and retrieve its current public IP:

```powershell
$JENKINS_INSTANCE_ID = aws ec2 describe-instances `
  --filters "Name=tag:Name,Values=shopops-jenkins" "Name=instance-state-name,Values=stopped" `
  --query "Reservations[].Instances[].InstanceId" --output text
if ([string]::IsNullOrWhiteSpace($JENKINS_INSTANCE_ID) -or $JENKINS_INSTANCE_ID -eq "None") {
  throw "No stopped Jenkins instance found."
}
aws ec2 start-instances --instance-ids $JENKINS_INSTANCE_ID
aws ec2 wait instance-running --instance-ids $JENKINS_INSTANCE_ID

$JENKINS_IP = aws ec2 describe-instances --instance-ids $JENKINS_INSTANCE_ID `
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text
$JENKINS_URL = "http://${JENKINS_IP}:8080"
Write-Output "Open Jenkins at $JENKINS_URL"
```

Wait a few minutes for Jenkins to start, then open the printed URL. The public
IP can change after the instance is stopped, so the previous
`terraform output -raw jenkins_url` and GitHub webhook URL may be stale. Update
the repository webhook payload URL to
`http://${JENKINS_IP}:8080/github-webhook/`. If your own public IP has changed,
update the Jenkins security-group `allowed_cidr` as described in Step 4.1.

## Pause Jenkins when it is not in use

Stop the Jenkins EC2 instance between work sessions to avoid its running
compute cost. Stopping preserves Jenkins configuration and its 20 GiB root
EBS volume, which may continue to incur storage charges. Jenkins and GitHub
webhook builds will be unavailable while it is stopped. This does not stop
EKS, its worker nodes, load balancers, or monitoring resources.

Find the running instance and stop it:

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

To remove Jenkins and its EC2 storage completely, use the `terraform destroy`
command in [Step 5 cleanup](README-STEP-5.md#clean-up-after-the-project).

Continue with [Step 5: Prometheus and Grafana monitoring](README-STEP-5.md).
