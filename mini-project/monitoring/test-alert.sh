#!/bin/bash
# Fire PodCrashLooping; check Prometheus > Alerts after ~2min
kubectl run crash-test -n monitoring --image=busybox --restart=Always -- sh -c 'exit 1'
echo "cleanup: kubectl delete pod crash-test -n monitoring"
