#!/bin/bash
# Run once (from lab CLI): give LabRole kubectl access to the cluster
set -x
CL=${1:-eks-shopops}
ARN=arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):role/LabRole
aws eks create-access-entry --cluster-name "$CL" --principal-arn "$ARN" || true
aws eks associate-access-policy --cluster-name "$CL" --principal-arn "$ARN" \
  --policy-arn arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy \
  --access-scope type=cluster
