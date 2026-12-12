# Step 5: Prometheus and Grafana monitoring

> Complete [Step 2](README-STEP-2.md) and [Step 3](README-STEP-3.md) first.
> Keep the Learner Lab and EKS cluster running. Run commands from
> `mini-project` in PowerShell.

Before installing monitoring, confirm the AWS session is active, the cluster
is `ACTIVE`, and all worker nodes are `Ready`. Keep `kubectl` within one minor
version of the EKS Kubernetes server version:

```powershell
aws sts get-caller-identity
aws eks describe-cluster --name eks-shopops --region us-east-1 `
  --query "cluster.status" --output text
kubectl version
kubectl get nodes
```

If EKS status checks are explicitly denied, refresh the Learner Lab
credentials. If worker nodes are `NotReady` or `SchedulingDisabled`, resolve
the node-group issue before installing Prometheus/Grafana.

## 5.1 Install Helm (once)

Install Helm if it is not already available, reopen PowerShell, and check it:

```powershell
winget install Helm.Helm
helm version
```

Check the version before installing the chart. The latest Helm release may
bundle a Kubernetes client newer than the EKS server; use a Helm release
documented as compatible with the cluster version rather than assuming the
latest version is compatible.

## 5.2 Install kube-prometheus-stack with persistent EBS gp3 storage

Choose a Grafana admin password and keep it out of Git. Apply the `gp3`
StorageClass and install the stack and CrashLoopBackOff alert rule:

```powershell
$GRAFANA_PW = "imad123"

kubectl apply -f .\monitoring\storageclass-gp3.yaml
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack `
  -n monitoring --create-namespace -f .\monitoring\values.yaml `
  --set-string "grafana.adminPassword=$GRAFANA_PW" --wait --timeout 10m
if ($LASTEXITCODE -ne 0) { throw "Helm monitoring install failed; inspect the release before continuing." }
kubectl apply -f .\monitoring\crashloop-rule.yaml
```

Do not apply the CrashLoopBackOff rule if Helm failed; the `monitoring`
namespace may not exist after a failed release. Check the release and CRD
readiness first:

```powershell
helm status monitoring -n monitoring
kubectl get nodes
kubectl get crd alertmanagers.monitoring.coreos.com -o yaml
kubectl get --raw='/readyz?verbose'
```

Continue only when the worker nodes are ready and the CRD has
`Established: True`. If `kubectl` warns that its minor version differs by
more than one from the EKS server, install a compatible `kubectl` version
before retrying Helm.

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

## 5.3 Import a Kubernetes dashboard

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

## 5.4 Test the CrashLoopBackOff alert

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

1. Start Learner Lab and repeat [Step 2](README-STEP-2.md) and
   [Step 3](README-STEP-3.md) to recreate EKS.
2. If you stopped Jenkins, find and start the stopped instance:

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
   $WEBHOOK_URL = "$JENKINS_URL/github-webhook/"
   Write-Output "Jenkins URL: $JENKINS_URL"
   Write-Output "GitHub webhook URL: $WEBHOOK_URL"
   ```

3. If Jenkins' public IP changed, update the GitHub webhook to the printed
   webhook URL.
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

Then follow the cleanup instructions in
[Step 6](README-STEP-6.md#clean-up) to remove its alarms, Lambda, and SNS
subscription before destroying the DynamoDB incidents table and EKS cluster.
Next, follow the infrastructure cleanup instructions in
[Step 3](README-STEP-3.md) to remove EKS and the application load balancer. To
remove the Jenkins instance and its separate Terraform state:

```powershell
$MYIP = (Invoke-RestMethod https://checkip.amazonaws.com).Trim()
Set-Location .\jenkins\terraform
terraform destroy -var "allowed_cidr=$MYIP/32" -var "key_name=vockey"
Set-Location ..\..
```

The remote-state S3 bucket and DynamoDB lock table are not removed by these
commands. Verify no unattached EBS volumes or leftover load balancers remain.
