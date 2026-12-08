resource "aws_ecr_repository" "repos" {
  for_each             = toset(var.ecr_repositories)
  name                 = each.value
  force_delete         = true # allows terraform destroy even when images exist
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}
