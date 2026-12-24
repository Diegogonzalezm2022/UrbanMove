terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }
}

provider "aws" {
  region = var.aws_region

  access_key                  = var.ministack_endpoint == null ? null : "test"
  secret_key                  = var.ministack_endpoint == null ? null : "test"
  skip_credentials_validation = var.ministack_endpoint != null
  skip_metadata_api_check     = var.ministack_endpoint != null
  # Glue builds tag ARNs with the account ID. MiniStack exposes that ID through
  # STS, so it must be requested instead of producing an ARN with an empty
  # account segment (glue:region::database/...).
  skip_requesting_account_id = false
  s3_use_path_style          = var.ministack_endpoint != null

  endpoints {
    events   = var.ministack_endpoint
    firehose = var.ministack_endpoint
    glue     = var.ministack_endpoint
    iam      = var.ministack_endpoint
    lambda   = var.ministack_endpoint
    logs     = var.ministack_endpoint
    s3       = var.ministack_endpoint
    sts      = var.ministack_endpoint
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
