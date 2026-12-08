variable "region" {
  type    = string
  default = "us-east-1"
}

variable "cluster_name" {
  type    = string
  default = "eks-shopops"
}

# Check available versions first:
# aws eks describe-cluster-versions --query 'clusterVersions[].[clusterVersion,status]' --output table
variable "kubernetes_version" {
  type    = string
  default = "1.34"
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.0.1.0/24", "10.0.2.0/24"]
}

variable "node_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "ecr_repositories" {
  type    = list(string)
  default = ["retail-ui", "retail-catalog", "retail-cart", "retail-orders", "retail-checkout"]
}
