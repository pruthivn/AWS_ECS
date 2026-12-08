variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "ap-south-2"
}

variable "project_name" {
  description = "Project prefix for naming AWS resources."
  type        = string
  default     = "healthcare-eks"
}

variable "cluster_name" {
  description = "Name of the Amazon EKS cluster."
  type        = string
  default     = "healthcare-eks-cluster"
}

variable "cluster_version" {
  description = "Kubernetes version for the EKS cluster."
  type        = string
  default     = "1.31"
}

variable "vpc_cidr" {
  description = "VPC CIDR block."
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs across two Availability Zones."
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24"]
}

variable "private_subnet_cidrs" {
  description = "Private subnet CIDRs across two Availability Zones."
  type        = list(string)
  default     = ["10.0.10.0/24", "10.0.11.0/24"]
}

variable "availability_zones" {
  description = "Pinned Availability Zones for the VPC subnets."
  type        = list(string)
  default     = ["ap-south-2a", "ap-south-2b"]
}

variable "node_instance_types" {
  description = "EC2 instance types for EKS managed node group."
  type        = list(string)
  default     = ["t3.medium"]
}

variable "desired_size" {
  description = "Desired number of EKS worker nodes."
  type        = number
  default     = 2
}

variable "min_size" {
  description = "Minimum number of EKS worker nodes."
  type        = number
  default     = 1
}

variable "max_size" {
  description = "Maximum number of EKS worker nodes."
  type        = number
  default     = 3
}

variable "ecr_repositories" {
  description = "ECR repositories to create for the microservices."
  type        = list(string)
  default     = ["patient-service", "appointment-service"]
}
