variable "aws_region" {
  description = "The AWS region to deploy resources in"
  type        = string
  default     = "us-east-1"
}

variable "aws_profile" {
  description = "The AWS CLI profile to use"
  type        = string
  default     = "default"
}

variable "project"{
    description = "Project name"
    type        = string
    default     = "serverless-etl"
}

variable "env"{
    description = "Environment tag (e.g., dev, prod, stage)"
    type        = string
    default     = "dev"
}