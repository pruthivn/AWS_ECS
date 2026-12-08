variable "aws_region" {
  description = "AWS region where the Terraform state bucket will be created."
  type        = string
  default     = "ap-south-2"
}

variable "state_bucket_name" {
  description = "Globally unique name for the S3 bucket storing Terraform remote state and lockfile."
  type        = string
  default     = "pruthivn-eks-tfstate-ap-south-2"
}
