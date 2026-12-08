variable "repository_names" {
  description = "List of ECR repository names to create."
  type        = list(string)
}

variable "tags" {
  description = "Common tags applied to ECR repositories."
  type        = map(string)
  default     = {}
}
