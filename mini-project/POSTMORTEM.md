# Post-mortem: failed rolling update of the `ui` service

*Blameless format: describe what the system and process allowed, not who made a mistake.*
*Fill in every `<...>` from your own terminal output (timestamps from `kubectl get events` and `kubectl rollout history`).*

| | |
|---|---|
| **Date / lab session** | <date> |
| **Service** | `ui` (namespace `retail`) |
| **Severity** | <e.g. SEV-3, controlled drill, no customer impact> |
| **Duration** | <detection to recovery, e.g. 4 min> |
| **Authors** | <names> |

## Summary
<2-3 sentences: a `ui` image tag that did not exist was rolled out; new pods failed to pull the image; the rollout was stopped and rolled back to the previous revision.>

## Impact
<Did the LoadBalancer keep answering HTTP 200 during the incident? How many replicas were available? State the evidence, e.g. the status-code loop.>

## Timeline (UTC)
| Time | Event |
|---|---|
| <hh:mm> | `kubectl set image` to `<bad tag>` |
| <hh:mm> | New pod in `ImagePullBackOff`; old pods still serving |
| <hh:mm> | `kubectl rollout status` timed out |
| <hh:mm> | `kubectl rollout undo` executed |
| <hh:mm> | Deployment back to revision <n>, all replicas Ready |

## Root cause
<Why was it possible to deploy a non-existent tag? e.g. no admission check or image-existence gate before `kubectl set image`.>

## What went well
- `maxUnavailable: 0` kept old pods serving while the new pod failed.
- Readiness/liveness probes prevented traffic to unhealthy pods.
- `kubectl rollout undo` restored service in <n> seconds.
- <add>

## What went wrong / was lucky
- <e.g. the failure was only detected after the `rollout status` timeout>
- <add>

## Action items
| Action | Type | Owner | Due |
|---|---|---|---|
| Verify the image exists in ECR before `kubectl set image` (Jenkins stage) | Prevent | <name> | <date> |
| Alert on `kube_deployment_status_replicas_unavailable > 0` (Prometheus) | Detect | <name> | <date> |
| <add> | | | |

## Lessons learned
<2-3 sentences>
