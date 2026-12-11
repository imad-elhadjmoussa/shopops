output "alarm_names" {
  value = [for alarm in aws_cloudwatch_metric_alarm.node_cpu : alarm.alarm_name]
}

output "lambda_function_name" {
  value = aws_lambda_function.incident_handler.function_name
}

output "sns_topic_arn" {
  value = aws_sns_topic.incidents.arn
}

output "report_bucket" {
  value = local.report_bucket
}

output "report_prefix" {
  value = local.report_prefix
}
