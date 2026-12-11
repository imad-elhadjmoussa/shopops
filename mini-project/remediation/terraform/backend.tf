terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }

  backend "s3" {
    key            = "shopops/remediation.tfstate"
    region         = "us-east-1"
    dynamodb_table = "shopops-tflock"
    encrypt        = true
  }
}
