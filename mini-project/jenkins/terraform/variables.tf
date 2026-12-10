variable "region" { default = "us-east-1" }
variable "instance_profile" { default = "LabInstanceProfile" }
variable "key_name" {
  type    = string
  default = null # existing EC2 keypair (optional)
}
variable "allowed_cidr" {
  type        = string
  description = "Public IPv4 CIDR allowed to access SSH and the Jenkins UI."
}
