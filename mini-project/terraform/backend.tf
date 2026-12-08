# Backend blocks cannot use variables: replace the bucket name by hand.
terraform {
  backend "s3" {
    bucket         = "shopops-tfstate-562472357440"
    key            = "shopops/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "shopops-tflock"
    encrypt        = true
  }
}
