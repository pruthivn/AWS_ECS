output "state_bucket_name" {
  description = "Name of the S3 bucket for Terraform remote state and locking."
  value       = aws_s3_bucket.terraform_state.bucket
}
