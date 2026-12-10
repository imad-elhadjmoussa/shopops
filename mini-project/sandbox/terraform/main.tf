terraform {
  required_providers { aws = { source = "hashicorp/aws", version = "~> 5.0" } }
  backend "s3" {} # key = shopops/sandbox.tfstate
}
provider "aws" { region = "us-east-1" }
data "aws_iam_role" "lab" { name = "LabRole" }
data "aws_availability_zones" "az" { state = "available" }

resource "aws_vpc" "v" {
  cidr_block           = "10.1.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "shopops-dev" }
}
resource "aws_internet_gateway" "igw" { vpc_id = aws_vpc.v.id }
resource "aws_subnet" "pub" {
  count                   = 2
  vpc_id                  = aws_vpc.v.id
  cidr_block              = "10.1.${count.index}.0/24"
  availability_zone       = data.aws_availability_zones.az.names[count.index]
  map_public_ip_on_launch = true
  tags = {
    Name                         = "shopops-dev-${count.index}"
    "kubernetes.io/role/elb"     = "1"
  }
}
resource "aws_route_table" "rt" {
  vpc_id = aws_vpc.v.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
}
resource "aws_route_table_association" "a" {
  count          = 2
  subnet_id      = aws_subnet.pub[count.index].id
  route_table_id = aws_route_table.rt.id
}

resource "aws_ecr_repository" "ui" {
  name         = "retail-ui-dev"
  force_delete = true
}

resource "aws_eks_cluster" "c" {
  name     = "eks-shopops-dev"
  role_arn = data.aws_iam_role.lab.arn
  version  = "1.30"
  vpc_config {
    subnet_ids              = aws_subnet.pub[*].id
    endpoint_public_access  = true
  }
}
resource "aws_eks_node_group" "n" {
  cluster_name    = aws_eks_cluster.c.name
  node_group_name = "dev-workers"
  node_role_arn   = data.aws_iam_role.lab.arn
  subnet_ids      = aws_subnet.pub[*].id
  instance_types  = ["t3.medium"]
  scaling_config {
    desired_size = 2
    max_size     = 3
    min_size     = 1
  }
}
resource "aws_eks_addon" "ebs" {
  cluster_name = aws_eks_cluster.c.name
  addon_name   = "aws-ebs-csi-driver"
  depends_on   = [aws_eks_node_group.n]
}
