# Step 7: HPA resilience and FinOps cleanup

> Needs a running EKS cluster with the app from [Step 2](README-STEP-2.md) and
> [Step 3](README-STEP-3.md). Steps 5 and 6 are **not** required. Run commands
> in PowerShell from the `mini-project` directory.

**Step 7 deliverable:** HPA scaling `ui` from 2 to 5 replicas under load, a
successful rolling update, a failed update rolled back, a one-page post-mortem,
and a CLI-verified cleanup.

## 7.0 Start the lab and check the cluster

```powershell
aws sts get-caller-identity
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl get nodes
kubectl get deployment -n retail
```

Expected: 2 `Ready` nodes and the 5 services (plus `carts-dynamodb`, `*-mysql`,
`*-redis`, `*-rabbitmq`) running. If the cluster does not exist, redo Steps 2 and 3.

## 7.1 Install metrics-server

EKS does not include it and the HPA cannot read CPU without it.

```powershell
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
kubectl rollout status deployment/metrics-server -n kube-system --timeout=120s
# wait ~60 s, then:
kubectl top nodes
kubectl top pods -n retail
```

If `kubectl top` says "Metrics API not available", wait another minute and retry.

## 7.2 Free memory, add the liveness probe, make updates zero-downtime

The cart already uses the real DynamoDB table (Step 3), so the local
`carts-dynamodb` pod is unused. Scaling it to 0 frees memory for the extra `ui` replicas.

```powershell
kubectl scale deployment carts-dynamodb -n retail --replicas=0

kubectl patch deployment ui -n retail --type=json --patch-file .\k8s\ui-hardening-patch.json
kubectl rollout status deployment/ui -n retail --timeout=180s
kubectl get deployment ui -n retail -o jsonpath="{.spec.template.spec.containers[0].livenessProbe}"
```

This adds the `livenessProbe` (grading criterion 3) and sets
`maxUnavailable: 0, maxSurge: 1`, so a rolling update never removes a healthy
pod before its replacement is ready.

## 7.3 Enable the HPA (2 to 5 replicas)

```powershell
kubectl apply -f .\k8s\hpa.yaml
kubectl get hpa ui -n retail
```

Expected within a minute: `TARGETS` shows a percentage (not `<unknown>`) and
`REPLICAS` is 2. Take a screenshot.

## 7.4 Load test

Terminal A (keep it open):

```powershell
kubectl get hpa ui -n retail -w
```

Terminal B:

```powershell
kubectl apply -f .\k8s\load-generator.yaml
kubectl top pods -n retail
kubectl get pods -n retail -l app.kubernetes.io/name=ui
```

Within 1-3 minutes the HPA should raise `REPLICAS` towards 5. Screenshot the
HPA output and the pod list. If some `ui` pods stay `Pending`, run
`kubectl describe pod <name> -n retail`. "Insufficient memory" means the two
nodes are full; that is a valid finding for your report (the node group is fixed
at 2 nodes), but you can also scale down another unused deployment to free room.

Stop the load and watch the scale-down (about 2-4 minutes):

```powershell
kubectl delete -f .\k8s\load-generator.yaml
kubectl get hpa ui -n retail -w
```

## 7.5 Rolling update and rollback

Get the public URL and start a status-code loop in a **second terminal** to
prove there is no downtime (the load balancer can take a few minutes to
answer after a fresh deploy):

```powershell
$LB = kubectl get svc ui -n retail -o jsonpath="{.status.loadBalancer.ingress[0].hostname}"
while ($true) { try { (Invoke-WebRequest -UseBasicParsing "http://$LB/" -TimeoutSec 5).StatusCode } catch { "FAIL" }; Start-Sleep 1 }
```

### a) Successful rolling update

Trigger the Jenkins pipeline (push a change under `src/ui` or **Build Now**), or
update manually:

```powershell
kubectl annotate deployment ui -n retail kubernetes.io/change-cause="update ui to new build" --overwrite
kubectl set image deployment/ui ui=<ACCOUNT>.dkr.ecr.us-east-1.amazonaws.com/retail-ui:<BUILD_NUMBER> -n retail
kubectl rollout status deployment/ui -n retail --timeout=180s
kubectl rollout history deployment/ui -n retail
```

(`kubectl set image` with the original `public.ecr.aws/...:1.6.3` image also works if no ECR build exists.)

### b) Failed update, then rollback (this is your incident for the post-mortem)

```powershell
Get-Date -Format o                                   # note the time
kubectl annotate deployment ui -n retail kubernetes.io/change-cause="bad image tag (drill)" --overwrite
kubectl set image deployment/ui ui=public.ecr.aws/aws-containers/retail-store-sample-ui:does-not-exist -n retail
kubectl rollout status deployment/ui -n retail --timeout=60s    # times out
kubectl get pods -n retail -l app.kubernetes.io/name=ui         # new pod ImagePullBackOff, old pods Running
kubectl describe pod -n retail -l app.kubernetes.io/name=ui | Select-String "Failed|BackOff"

Get-Date -Format o
kubectl rollout undo deployment/ui -n retail
kubectl rollout status deployment/ui -n retail --timeout=180s
kubectl rollout history deployment/ui -n retail
kubectl get deployment ui -n retail -o jsonpath="{.spec.template.spec.containers[0].image}"
```

Expected: the status-code loop keeps printing `200` throughout, because old pods
keep serving while the new pod cannot start. Keep the timestamps and outputs.

## 7.6 Post-mortem

Fill in [POSTMORTEM.md](POSTMORTEM.md) (one page) using the failed-update drill above.

## 7.7 Cleanup (mandatory at the end of every session)

```powershell
.\scripts\cleanup.ps1
```

It removes the load generator, HPA, services (load balancers), Step 5 monitoring
if present, the Step 6 remediation stack if present, runs `terraform destroy`,
and prints leftover checks. Every list at the end must be empty, except the
Jenkins instance, which is kept unless you add `-IncludeJenkins`. Stop it
instead if you plan to resume (`aws ec2 stop-instances --instance-ids <id>`).
The state bucket and lock table are intentionally kept.

## Evidence checklist

- [ ] `kubectl top nodes` working
- [ ] `kubectl get hpa` at 2 replicas, then scaled up under load, then scaled down
- [ ] `livenessProbe` visible in the Deployment
- [ ] Status-code loop showing 200 during the rolling update
- [ ] `kubectl rollout history` after update and after undo
- [ ] Completed `POSTMORTEM.md`
- [ ] Cleanup output with empty leftover lists
