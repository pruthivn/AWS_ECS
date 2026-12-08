terraform {
  # Uses S3 native state locking (use_lockfile = true, Terraform >= 1.11).
  # Pass bucket, region, and key via -backend-config flags at init time:
  #   terraform init -backend-config="bucket=<STATE_BUCKET>" \
  #                  -backend-config="region=<AWS_REGION>" \
  #                  -backend-config="key=eks-cluster/terraform.tfstate"
  backend "s3" {
    use_lockfile = true
    encrypt      = true
  }
}
