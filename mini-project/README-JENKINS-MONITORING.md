# ShopOps: Jenkins CI/CD and Prometheus/Grafana Monitoring

This guide continues [README.md](README.md) and covers Step 4 (Jenkins CI/CD
pipeline) and Step 5 (Prometheus and Grafana monitoring).

> **Prerequisite:** Steps 1 to 3 of `README.md` are done **in the same Learner
> Lab session**: the EKS cluster has two `Ready` nodes and the retail store is
> reachable through the `ui` load balancer.
>
> Commands use PowerShell on Windows. Run them from the `mini-project`
> directory unless a command first changes directory.

## Project layout (added by this guide)

```text
mini-project/
|-- jenkins/
|   |-- terraform/              # Jenkins EC2 (t3.small + LabRole), security group
|   |   |-- main.tf
|   |   |-- variables.tf
|   |   |-- outputs.tf
|   |   |-- user-data.sh        # Installs Jenkins, Docker, Trivy, kubectl, AWS CLI
|   |   `-- backend.hcl.example
|   |-- Jenkinsfile             # Build -> Trivy -> Push ECR -> Deploy EKS -> rollout
|   `-- k8s-deployer.yaml       # Least-privilege ServiceAccount used by Jenkins
|-- monitoring/
|   |-- storageclass-gp3.yaml   # EBS gp3 StorageClass for Prometheus/Grafana
|   |-- values.yaml             # kube-prometheus-stack settings
|   |-- crashloop-rule.yaml     # PrometheusRule: PodCrashLooping
|   |-- test-alert.sh
|   |-- cleanup.sh
|   `-- dashboards/             # Exported Grafana dashboard JSON (deliverable)
`-- README-JENKINS-MONITORING.md
```

## How Jenkins authenticates (no AWS keys anywhere)

- **AWS (ECR push):** the Jenkins EC2 instance uses `LabInstanceProfile`, which
  carries `LabRole`. The AWS CLI on the instance picks up temporary
  credentials automatically.
- **Kubernetes (deploy):** the EKS worker nodes already use `LabRole`, so EKS
  registers `LabRole` as a *node* identity, which cannot be given admin rights.
  Jenkins therefore uses a dedicated Kubernetes ServiceAccount
  (`jenkins-deployer`) that can only update Deployments in the `retail`
  namespace. Its kubeconfig is stored as a Jenkins credential, never in Git.

## Session variables

Set these at the start of every PowerShell session:

```powershell
$ACCOUNT = aws sts get-caller-identity --query Account --output text
$REGION  = "us-east-1"
$BUCKET  = "shopops-tfstate-$ACCOUNT"
$LABROLE = "arn:aws:iam::${ACCOUNT}:role/LabRole"
```

## Step 4: Jenkins CI/CD pipeline

### 4.1 Provision the Jenkins server

Create the backend configuration (same state bucket and lock table as Step 1,
different state key). `backend.hcl` contains your account ID and is ignored
by Git.

```powershell
Set-Location .\jenkins\terraform
@"
bucket         = "$BUCKET"
key            = "shopops/jenkins.tfstate"
region         = "us-east-1"
dynamodb_table = "shopops-tflock"
"@ | Set-Content -Path backend.hcl -Encoding ascii

$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
terraform init -backend-config="backend.hcl"
terraform apply -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
terraform output
Set-Location ..\..
```

`allowed_cidr` limits SSH and the Jenkins UI to your own IP; GitHub's webhook
IP ranges are allowed separately. `vockey` is the key pair that every Learner
Lab provides.

Expected: `jenkins_url` and `webhook_url` outputs. Wait 5 to 10 minutes for
the user-data script to finish installing everything.

### 4.2 Unlock Jenkins

In the Learner Lab page, open **AWS Details**, download the **PEM** key
(`labsuser.pem`) and keep it **outside** the repository (for example in
`Downloads`). Restrict its permissions once, then read the initial password:

```powershell
$PEM = "$HOME\Downloads\labsuser.pem"
icacls $PEM /inheritance:r
icacls $PEM /grant:r "$($env:USERNAME):(R)"

$JENKINS_IP = terraform -chdir=jenkins/terraform output -raw jenkins_url
$JENKINS_IP = ($JENKINS_IP -replace "http://", "") -replace ":8080", ""
ssh -i $PEM ubuntu@$JENKINS_IP "sudo cat /var/lib/jenkins/secrets/initialAdminPassword"
```

Open `jenkins_url` in a browser, paste the password, choose **Install suggested
plugins**, and create your admin user.

If Jenkins does not respond after 10 minutes, check the installation log:

```powershell
ssh -i $PEM ubuntu@$JENKINS_IP "sudo tail -50 /var/log/cloud-init-output.log"
```

### 4.3 Give Jenkins access to the cluster (every new cluster)

Confirm that `LabRole` is registered as a node identity (this is why Jenkins
cannot simply use `LabRole` for kubectl):

```powershell
aws eks describe-access-entry --cluster-name eks-shopops `
  --principal-arn $LABROLE --query "accessEntry.type"
```

Expected: `"EC2_LINUX"`.

Create the least-privilege ServiceAccount and build its kubeconfig in a
temporary file outside the repository:

```powershell
kubectl apply -f .\jenkins\k8s-deployer.yaml

$SERVER = aws eks describe-cluster --name eks-shopops --query "cluster.endpoint" --output text
$CA     = aws eks describe-cluster --name eks-shopops --query "cluster.certificateAuthority.data" --output text
$TOKEN_B64 = kubectl get secret jenkins-deployer-token -n retail -o jsonpath="{.data.token}"
$TOKEN  = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($TOKEN_B64))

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

Expected: `yes`.

In Jenkins, go to **Manage Jenkins > Credentials > System > Global credentials >
Add Credentials**:

- Kind: **Secret file**
- File: `%TEMP%\jenkins-kubeconfig`
- ID: `eks-kubeconfig`

Then delete the local copy:

```powershell
Remove-Item "$env:TEMP\jenkins-kubeconfig"
```

> The cluster is destroyed at the end of every session, so repeat 4.3 after
> each new `terraform apply`. In Jenkins, open the existing `eks-kubeconfig`
> credential, click **Update**, and upload the new file.

### 4.4 Create the pipeline job

Your fork must be public (the default for a fork), or Jenkins needs GitHub
credentials to clone it.

1. **New Item** > name `shopops-ui` > **Pipeline** > OK.
2. **Triggers:** tick **GitHub hook trigger for GITScm polling**.
3. **Pipeline:** Definition **Pipeline script from SCM**, SCM **Git**,
   Repository URL `https://github.com/<YOUR_GITHUB_USERNAME>/shopops.git`,
   Branch `*/main`.
4. **Script Path:** `mini-project/jenkins/Jenkinsfile`
5. Save, then click **Build Now** once. The first build registers the webhook
   trigger.

The first build compiles the UI with Maven on a small instance and can take
10 to 15 minutes; later builds are faster.

Expected: all stages green (Build, Trivy Scan, Push to ECR, Deploy to EKS).
Verify that the `ui` Deployment now runs your ECR image:

```powershell
kubectl get deployment ui -n retail `
  -o jsonpath="{.spec.template.spec.containers[0].image}"
aws ecr list-images --repository-name retail-ui
```

The Trivy vulnerability table (HIGH/CRITICAL) is in the build's **Console
Output**. `--exit-code 0` reports vulnerabilities without failing the build.

If the rollout does not become healthy within 180 seconds, the pipeline rolls
back to the previous revision and marks the build as failed.

### 4.5 Configure the GitHub webhook

In your GitHub fork: **Settings > Webhooks > Add webhook**:

- Payload URL: the `webhook_url` output (ends with `/github-webhook/`)
- Content type: `application/json`
- Events: **Just the push event**

GitHub sends a ping; it should show a green tick. Test the full flow by
committing a small change under `src/ui` and pushing it. A new build should
start automatically.

### Step 4 deliverable

A push to GitHub triggers Jenkins, which builds the UI image, scans it with
Trivy, pushes it to ECR, deploys it to EKS, and waits for the rollout. Capture
the Jenkins stage view, the Trivy output, the ECR image list, and the new image
in the `ui` Deployment.

### Step 4 troubleshooting

| Symptom | Fix |
| --- | --- |
| `permission denied ... docker.sock` | `ssh -i $PEM ubuntu@$JENKINS_IP "sudo systemctl restart jenkins"` |
| `Unable to locate credentials` | The instance is not using `LabInstanceProfile`; check `instance_profile` in `variables.tf` |
| kubectl `Unauthorized` or connection error | The cluster was recreated; redo 4.3 and update the credential |
| Webhook shows a red cross | The Jenkins public IP changed; update the webhook URL (see below) |
| Pipeline not triggered by pushes | Run **Build Now** once after creating the job |

## Step 5: Prometheus and Grafana monitoring

### 5.1 Install Helm (once)

```powershell
winget install Helm.Helm
```

Close and reopen PowerShell, then run `helm version`.

### 5.2 Install kube-prometheus-stack

`values.yaml` gives Prometheus (8 GiB) and Grafana (5 GiB) persistent EBS gp3
volumes and disables the control-plane scrape targets that EKS hides (they
would otherwise fire false "down" alerts). Choose a Grafana admin password; do
not commit it.

```powershell
$GRAFANA_PW = "<choose-a-password>"

kubectl apply -f .\monitoring\storageclass-gp3.yaml
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack `
  -n monitoring --create-namespace -f .\monitoring\values.yaml `
  --set grafana.adminPassword=$GRAFANA_PW --wait --timeout 10m
kubectl apply -f .\monitoring\crashloop-rule.yaml
```

Check the pods and volumes:

```powershell
kubectl get pods,pvc -n monitoring
kubectl get service monitoring-grafana -n monitoring
```

Expected: all pods `Running`, both PVCs `Bound` with StorageClass
`gp3-monitoring`, and an external hostname on `monitoring-grafana`.

If a pod stays `Pending`, the two nodes are short of memory. Free the unused
local DynamoDB container and check again:

```powershell
kubectl scale deployment carts-dynamodb -n retail --replicas=0
kubectl describe pod <pending-pod-name> -n monitoring
```

### 5.3 Grafana dashboard

Open `http://<grafana-hostname>` and log in as `admin` with your password.
The stack already includes many dashboards under **Dashboards** (for example
**Kubernetes / Compute Resources / Namespace (Pods)**: pick namespace
`retail`).

Import the required Kubernetes dashboard:

1. **Dashboards > New > Import**, enter ID `15760`, click **Load**.
2. Select the **Prometheus** data source and click **Import**.

Export it as JSON (deliverable): open the dashboard, **Share > Export**, enable
**Export for sharing externally**, and **Save to file**. Save it as
`monitoring/dashboards/kubernetes-views.json` and commit it.

Prove that storage is persistent by deleting the Grafana pod. The imported
dashboard must still be there after the pod restarts:

```powershell
kubectl delete pod -n monitoring -l app.kubernetes.io/name=grafana
kubectl get pods -n monitoring -w
```

### 5.4 Test the CrashLoopBackOff alert

Start a pod that always crashes:

```powershell
kubectl run crash-test -n monitoring --image=busybox --restart=Always -- sh -c "exit 1"
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090
```

Open `http://localhost:9090/alerts`. `PodCrashLooping` goes from **Pending**
to **Firing** after about 2 minutes. Capture a screenshot, then press
`Ctrl+C` and clean up:

```powershell
kubectl delete pod crash-test -n monitoring
```

### Step 5 deliverable

Prometheus and Grafana run in the `monitoring` namespace on persistent EBS gp3
volumes, the Kubernetes dashboard is imported and exported as JSON, and the
`PodCrashLooping` rule has been shown firing.

## Starting a new lab session

1. Start the lab and set the session variables.
2. Re-run Steps 2 and 3 from `README.md`.
3. The Jenkins instance restarts with a **new public IP**. Get it and update
   the GitHub webhook URL:

   ```powershell
   aws ec2 describe-instances --filters "Name=tag:Name,Values=shopops-jenkins" `
     "Name=instance-state-name,Values=running" `
     --query "Reservations[].Instances[].PublicIpAddress" --output text
   ```

   If your own IP changed, re-run the 4.1 `terraform apply` with the new
   `allowed_cidr`.
4. Redo 4.3 (new cluster, new kubeconfig credential).
5. Re-run 5.2 if you need monitoring in this session.

## Clean up at the end of each session

Remove monitoring first so its EBS volumes and Grafana load balancer are
deleted, then follow the cleanup in `README.md`:

```powershell
helm uninstall monitoring -n monitoring
kubectl delete pvc --all -n monitoring
kubectl delete namespace monitoring
kubectl delete storageclass gp3-monitoring
```

Jenkins: the instance is stopped automatically when the lab session ends and
only its 20 GiB disk is billed while stopped. To remove it completely (for
example at the end of the project):

```powershell
Set-Location .\jenkins\terraform
terraform destroy -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
Set-Location ..\..
```

Check that nothing is left over:

```powershell
aws ec2 describe-volumes --filters Name=status,Values=available --query "Volumes[].VolumeId"
aws elb describe-load-balancers --query "LoadBalancerDescriptions[].LoadBalancerName"
```
