variable "aws_region" {
  type        = string
  description = "AWS region for the demo instance."
  default     = "us-east-1"
}

variable "instance_type" {
  type        = string
  description = "EC2 size. t3.medium (~4 GB) is the minimum comfortable size for API + Streamlit + Postgres + Redis."
  default     = "t3.medium"
}

variable "project_name" {
  type        = string
  default     = "ai-rag-bi"
}

variable "allowed_ssh_cidr" {
  type        = string
  description = "CIDR allowed to SSH. Prefer your public IP/32."
  default     = "0.0.0.0/0"
}

variable "allowed_app_cidr" {
  type        = string
  description = "CIDR allowed to reach the dashboard and API."
  default     = "0.0.0.0/0"
}
