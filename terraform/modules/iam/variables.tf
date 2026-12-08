variable "project_name" {
  description = "Prefix used for IAM role names."
  type        = string
}

variable "tags" {
  description = "Common tags applied to IAM roles."
  type        = map(string)
  default     = {}
}
