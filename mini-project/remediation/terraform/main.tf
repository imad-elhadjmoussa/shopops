provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "shopops"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_iam_role" "lab_role" {
  name = "LabRole"
}

data "aws_dynamodb_table" "incidents" {
  name = "shopops-incidents"
}

data "aws_instances" "eks_workers" {
  filter {
    name   = "tag:eks:cluster-name"
    values = [var.cluster_name]
  }

  filter {
    name   = "instance-state-name"
    values = ["running"]
  }
}

data "archive_file" "incident_handler" {
  type        = "zip"
  source_file = "${path.module}/../handler.py"
  output_path = "${path.module}/incident-handler.zip"
}

locals {
  lambda_name    = "shopops-incident-remediation"
  report_bucket  = "shopops-tfstate-${data.aws_caller_identity.current.account_id}"
  report_prefix  = trimsuffix(var.report_prefix, "/")
  log_group_name = "/aws/lambda/${local.lambda_name}"
}

resource "terraform_data" "require_eks_workers" {
  input = data.aws_instances.eks_workers.ids

  lifecycle {
    precondition {
      condition     = length(data.aws_instances.eks_workers.ids) > 0
      error_message = "No running EC2 workers were found for the EKS cluster. Create the cluster and node group before applying Step 6."
    }
  }
}

resource "aws_sns_topic" "incidents" {
  name = "shopops-eks-incidents"
}

resource "aws_cloudwatch_log_group" "incident_handler" {
  name              = local.log_group_name
  retention_in_days = 14
}

resource "aws_iam_role_policy" "incident_handler" {
  name = "shopops-incident-remediation"
  role = data.aws_iam_role.lab_role.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.incident_handler.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem"]
        Resource = data.aws_dynamodb_table.incidents.arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = "arn:aws:s3:::${local.report_bucket}/${local.report_prefix}/*"
      }
    ]
  })
}

resource "aws_lambda_function" "incident_handler" {
  function_name    = local.lambda_name
  description      = "Records EKS node CPU alarm incidents in DynamoDB and S3."
  role             = data.aws_iam_role.lab_role.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  filename         = data.archive_file.incident_handler.output_path
  source_code_hash = data.archive_file.incident_handler.output_base64sha256
  timeout          = 30

  environment {
    variables = {
      INCIDENTS_TABLE = data.aws_dynamodb_table.incidents.name
      REPORT_BUCKET   = local.report_bucket
      REPORT_PREFIX   = local.report_prefix
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.incident_handler,
    aws_iam_role_policy.incident_handler
  ]
}

resource "aws_lambda_permission" "allow_sns" {
  statement_id  = "AllowShopOpsIncidentTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.incident_handler.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.incidents.arn
}

resource "aws_sns_topic_subscription" "incident_handler" {
  topic_arn = aws_sns_topic.incidents.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.incident_handler.arn

  depends_on = [aws_lambda_permission.allow_sns]
}

resource "aws_cloudwatch_metric_alarm" "node_cpu" {
  for_each = toset(data.aws_instances.eks_workers.ids)

  alarm_name          = "shopops-eks-node-cpu-${each.value}"
  alarm_description   = "Average CPU utilization is above 75% for two consecutive 5-minute periods on EKS worker ${each.value}."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 300
  statistic           = "Average"
  threshold           = 75
  unit                = "Percent"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.incidents.arn]

  dimensions = {
    InstanceId = each.value
  }

  depends_on = [terraform_data.require_eks_workers]
}
