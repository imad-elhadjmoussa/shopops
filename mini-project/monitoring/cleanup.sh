#!/bin/bash
helm uninstall monitoring -n monitoring
kubectl delete pvc --all -n monitoring
kubectl delete ns monitoring
kubectl delete sc gp3-monitoring
