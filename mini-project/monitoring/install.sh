#!/bin/bash
set -e
cd "$(dirname "$0")"
kubectl apply -f storageclass-gp3.yaml
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace -f values.yaml \
  --set grafana.adminPassword="${GRAFANA_PW:?export GRAFANA_PW}" --wait --timeout 10m
kubectl apply -f crashloop-rule.yaml
kubectl get svc -n monitoring monitoring-grafana
