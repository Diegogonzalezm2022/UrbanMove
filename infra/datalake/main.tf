locals {
  bucket_name = coalesce(
    var.bucket_name,
    "${var.project_name}-datalake-${data.aws_caller_identity.current.account_id}-${data.aws_region.current.name}"
  )

  event_types = jsondecode(file("${path.module}/../../docs/contracts/analytics-event.schema.json")).properties.event_type.enum

  common_tags = {
    Project     = var.project_name
    ManagedBy   = "Terraform"
    DataProduct = "analytical-datalake"
  }
}

resource "aws_s3_bucket" "datalake" {
  bucket = local.bucket_name
  tags   = local.common_tags
}

resource "aws_s3_bucket_public_access_block" "datalake" {
  bucket                  = aws_s3_bucket.datalake.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "datalake" {
  bucket = aws_s3_bucket.datalake.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "datalake" {
  bucket = aws_s3_bucket.datalake.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "datalake" {
  bucket = aws_s3_bucket.datalake.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = false
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "datalake" {
  bucket = aws_s3_bucket.datalake.id

  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "datalake_bucket" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["s3:*"]
    resources = [aws_s3_bucket.datalake.arn, "${aws_s3_bucket.datalake.arn}/*"]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "datalake" {
  bucket = aws_s3_bucket.datalake.id
  policy = data.aws_iam_policy_document.datalake_bucket.json
}

resource "aws_cloudwatch_event_bus" "domain_events" {
  name = var.event_bus_name
  tags = local.common_tags
}

resource "aws_cloudwatch_event_rule" "urbanmove_events" {
  name           = "${var.project_name}-datalake-events"
  description    = "Captures versioned UrbanMove domain events for the analytical lake."
  event_bus_name = aws_cloudwatch_event_bus.domain_events.name
  tags           = local.common_tags

  event_pattern = jsonencode({
    source        = [{ prefix = var.event_source_prefix }]
    "detail-type" = ["UrbanMoveDomainEvent"]
    detail = {
      event_type = local.event_types
    }
  })
}

data "archive_file" "lambdas" {
  type        = "zip"
  source_dir  = "${path.module}/../../lambdas"
  output_path = "${path.module}/.terraform/datalake-lambdas.zip"
}

resource "aws_iam_role" "raw" {
  name = "${var.project_name}-datalake-raw"
  tags = local.common_tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "raw" {
  name = "write-raw-and-logs"
  role = aws_iam_role.raw.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = "${aws_s3_bucket.datalake.arn}/raw/*"
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = "${aws_cloudwatch_log_group.raw.arn}:*"
      },
    ]
  })
}

resource "aws_cloudwatch_log_group" "raw" {
  name              = "/aws/lambda/${var.project_name}-datalake-raw"
  retention_in_days = 30
  tags              = local.common_tags
}

resource "aws_lambda_function" "raw" {
  function_name    = "${var.project_name}-datalake-raw"
  description      = "Stores the original EventBridge envelope in the Raw layer."
  role             = aws_iam_role.raw.arn
  runtime          = "python3.12"
  handler          = "datalake_raw.handler.handle_eventbridge_event"
  filename         = data.archive_file.lambdas.output_path
  source_code_hash = data.archive_file.lambdas.output_base64sha256
  timeout          = 120
  memory_size      = 512
  tags             = local.common_tags

  environment {
    variables = merge(
      {
        DATALAKE_BUCKET = aws_s3_bucket.datalake.id
      },
      var.ministack_endpoint == null ? {} : {
        S3_ENDPOINT_URL = "http://localhost:4566"
      }
    )
  }

  depends_on = [aws_iam_role_policy.raw]
}

resource "aws_iam_role" "trusted" {
  name = "${var.project_name}-datalake-trusted"
  tags = local.common_tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "trusted" {
  name = "read-raw-write-trusted-quarantine-and-logs"
  role = aws_iam_role.trusted.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetObject"], Resource = "${aws_s3_bucket.datalake.arn}/raw/*" },
      { Effect = "Allow", Action = ["s3:PutObject"], Resource = ["${aws_s3_bucket.datalake.arn}/trusted/*", "${aws_s3_bucket.datalake.arn}/quarantine/*"] },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.trusted.arn}:*" },
    ]
  })
}

resource "aws_cloudwatch_log_group" "trusted" {
  name              = "/aws/lambda/${var.project_name}-datalake-trusted"
  retention_in_days = 30
  tags              = local.common_tags
}

resource "aws_lambda_function" "trusted" {
  function_name    = "${var.project_name}-datalake-trusted"
  description      = "Validates and promotes Raw records to the Trusted layer."
  role             = aws_iam_role.trusted.arn
  runtime          = "python3.12"
  handler          = "datalake_trusted.handler.handle_s3_event"
  filename         = data.archive_file.lambdas.output_path
  source_code_hash = data.archive_file.lambdas.output_base64sha256
  timeout          = 120
  memory_size      = 512
  tags             = local.common_tags
  environment { variables = { DATALAKE_BUCKET = aws_s3_bucket.datalake.id } }
  depends_on = [aws_iam_role_policy.trusted]
}

resource "aws_iam_role" "curated" {
  name = "${var.project_name}-datalake-curated"
  tags = local.common_tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "curated" {
  name = "read-trusted-write-curated-and-logs"
  role = aws_iam_role.curated.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetObject"], Resource = "${aws_s3_bucket.datalake.arn}/trusted/*" },
      { Effect = "Allow", Action = ["s3:PutObject"], Resource = "${aws_s3_bucket.datalake.arn}/curated/*" },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.curated.arn}:*" },
    ]
  })
}

resource "aws_cloudwatch_log_group" "curated" {
  name              = "/aws/lambda/${var.project_name}-datalake-curated"
  retention_in_days = 30
  tags              = local.common_tags
}

resource "aws_lambda_function" "curated" {
  function_name    = "${var.project_name}-datalake-curated"
  description      = "Projects Trusted records into the Curated analytical layer."
  role             = aws_iam_role.curated.arn
  runtime          = "python3.12"
  handler          = "datalake_curated.handler.handle_s3_event"
  filename         = data.archive_file.lambdas.output_path
  source_code_hash = data.archive_file.lambdas.output_base64sha256
  timeout          = 120
  memory_size      = 512
  tags             = local.common_tags
  environment { variables = { DATALAKE_BUCKET = aws_s3_bucket.datalake.id } }
  depends_on = [aws_iam_role_policy.curated]
}

resource "aws_lambda_permission" "eventbridge_invoke_raw" {
  statement_id  = "AllowEventBridgeToInvokeRaw"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.raw.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.urbanmove_events.arn
}

resource "aws_cloudwatch_event_target" "raw_lambda" {
  event_bus_name = aws_cloudwatch_event_bus.domain_events.name
  rule           = aws_cloudwatch_event_rule.urbanmove_events.name
  arn            = aws_lambda_function.raw.arn
}

resource "aws_lambda_permission" "s3_invoke_trusted" {
  statement_id  = "AllowRawObjectsToInvokeTrusted"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.trusted.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.datalake.arn
}

resource "aws_lambda_permission" "s3_invoke_curated" {
  statement_id  = "AllowTrustedObjectsToInvokeCurated"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.curated.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.datalake.arn
}

resource "aws_s3_bucket_notification" "layer_transitions" {
  bucket = aws_s3_bucket.datalake.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.trusted.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "raw/"
    filter_suffix       = ".gz"
  }

  lambda_function {
    lambda_function_arn = aws_lambda_function.curated.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "trusted/"
    filter_suffix       = ".gz"
  }

  depends_on = [aws_lambda_permission.s3_invoke_trusted, aws_lambda_permission.s3_invoke_curated]
}

resource "aws_glue_catalog_database" "analytics" {
  name = replace("${var.project_name}_analytics", "-", "_")
}

resource "aws_iam_role" "glue_crawlers" {
  name = "${var.project_name}-datalake-glue-crawlers"
  tags = local.common_tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "glue.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "glue_service" {
  role       = aws_iam_role.glue_crawlers.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole"
}

resource "aws_iam_role_policy" "glue_s3_read" {
  name = "read-datalake-layers"
  role = aws_iam_role.glue_crawlers.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject", "s3:ListBucket"]
      Resource = [aws_s3_bucket.datalake.arn, "${aws_s3_bucket.datalake.arn}/*"]
    }]
  })
}

resource "aws_glue_crawler" "layers" {
  for_each = toset(["raw", "trusted", "curated"])

  name          = "${var.project_name}-datalake-${each.key}"
  database_name = aws_glue_catalog_database.analytics.name
  role          = aws_iam_role.glue_crawlers.arn
  schedule      = "cron(0 * * * ? *)"
  table_prefix  = "${each.key}_"
  tags          = local.common_tags

  s3_target {
    path = "s3://${aws_s3_bucket.datalake.id}/${each.key}/"
  }

  depends_on = [
    aws_iam_role_policy_attachment.glue_service,
    aws_iam_role_policy.glue_s3_read,
  ]
}
