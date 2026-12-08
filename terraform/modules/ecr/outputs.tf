output "repository_urls" {
  description = "Map of ECR repository names to their URLs."
  value       = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}
