variable "aws_region" {
  description = "AWS region where the analytical data lake is deployed."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix used for names of AWS resources."
  type        = string
  default     = "urbanmove"
}

variable "bucket_name" {
  description = "Optional globally unique S3 bucket name."
  type        = string
  default     = null
}

variable "event_bus_name" {
  description = "Name of the EventBridge bus receiving domain events."
  type        = string
  default     = "urbanmove-domain-events"
}

variable "event_source_prefix" {
  description = "EventBridge source prefix used by UrbanMove producers."
  type        = string
  default     = "com.urbanmove."
}

variable "ministack_endpoint" {
  description = "Optional MiniStack endpoint for local development. Leave unset for AWS."
  type        = string
  default     = null

  validation {
    condition     = var.ministack_endpoint == null || can(regex("^https?://", var.ministack_endpoint))
    error_message = "ministack_endpoint must be an HTTP(S) URL when set."
  }
}
