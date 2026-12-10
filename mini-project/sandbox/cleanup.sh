#!/bin/bash
kubectl delete svc --all -n retail
bash "$(dirname "$0")/../monitoring/cleanup.sh"
cd "$(dirname "$0")/terraform" && terraform destroy -auto-approve
