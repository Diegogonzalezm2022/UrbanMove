terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  access_key                  = var.ministack_endpoint == null ? null : "test"
  secret_key                  = var.ministack_endpoint == null ? null : "test"
  skip_credentials_validation = var.ministack_endpoint != null
  skip_metadata_api_check     = var.ministack_endpoint != null
  skip_requesting_account_id  = var.ministack_endpoint != null

  endpoints {
    ecr  = var.ministack_endpoint
    ecs  = var.ministack_endpoint
    iam  = var.ministack_endpoint
    logs = var.ministack_endpoint
  }
}
