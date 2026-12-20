output "cluster_name" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.this.name
}

output "repository_urls" {
  description = "ECR repository URLs for the service images."
  value       = { for name, repository in aws_ecr_repository.services : name => repository.repository_url }
}

output "service_names" {
  description = "ECS service names."
  value       = { for name in ["identity", "profiles", "reservations", "rides"] : name => "${var.project_name}-${name}" }
}
