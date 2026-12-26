output "url" {
  description = "Open this once the first instance passes its health check."
  value       = "http://${aws_lb.this.dns_name}"
}

output "asg_name" {
  description = "Auto Scaling group name, for start-instance-refresh."
  value       = aws_autoscaling_group.app.name
}

output "artifact_bucket" {
  description = "Bucket the workflow uploads the jar to."
  value       = aws_s3_bucket.artifacts.id
}

output "artifact_key" {
  description = "Object key the instances download at boot."
  value       = var.jar_key
}

output "deploy_role_arn" {
  description = "Role GitHub Actions assumes through OIDC. Store it as a repository variable, not a secret."
  value       = aws_iam_role.deploy.arn
}

output "load_balancer_dns" {
  description = "Raw DNS name, useful for a CNAME."
  value       = aws_lb.this.dns_name
}

output "log_group" {
  description = "CloudWatch log group the instances write to. Tail it with aws logs tail."
  value       = aws_cloudwatch_log_group.app.name
}
