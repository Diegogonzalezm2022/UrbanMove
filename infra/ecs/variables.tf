variable "aws_region" {
  description = "AWS region used by ECS and ECR."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix used for ECS, ECR and CloudWatch resources."
  type        = string
  default     = "urbanmove"
}

variable "ministack_endpoint" {
  description = "MiniStack endpoint reachable by Terraform from the host. Leave null for AWS."
  type        = string
  default     = null

  validation {
    condition     = var.ministack_endpoint == null || can(regex("^https?://", var.ministack_endpoint))
    error_message = "ministack_endpoint must be an HTTP(S) URL when set."
  }
}

variable "ministack_task_endpoint" {
  description = "MiniStack endpoint reachable by ECS tasks."
  type        = string
  default     = "http://ministack:4566"

  validation {
    condition     = var.ministack_task_endpoint == null || can(regex("^https?://", var.ministack_task_endpoint))
    error_message = "ministack_task_endpoint must be an HTTP(S) URL when set."
  }
}

variable "desired_count" {
  description = "Number of tasks for every ECS service."
  type        = number
  default     = 1

  validation {
    condition     = var.desired_count >= 0
    error_message = "desired_count must be zero or greater."
  }
}

variable "image_tag" {
  description = "Tag shared by the four service images."
  type        = string
  default     = "dev"
}

variable "ecs_network_mode" {
  description = "ECS network mode. bridge keeps MiniStack tasks on the Docker network."
  type        = string
  default     = "bridge"

  validation {
    condition     = contains(["bridge", "host", "none"], var.ecs_network_mode)
    error_message = "ecs_network_mode must be bridge, host or none."
  }
}
