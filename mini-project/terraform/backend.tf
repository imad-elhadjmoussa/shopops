# Supply the account-specific bucket during terraform init.
terraform {
  backend "s3" {
    key            = "shopops/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "shopops-tf-lock"
    encrypt        = true
  }
}
