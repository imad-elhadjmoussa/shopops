variable "region" { default = "us-east-1" }
variable "instance_profile" { default = "LabInstanceProfile" }
variable "key_name" {
  type    = string
  default = null # existing EC2 keypair (optional)
}
variable "allowed_cidr" {
  type    = string
  default = "0.0.0.0/0" # restrict to your IP/32
}
