locals {
  services = toset([
    "identity",
    "profiles",
    "reservations",
    "rides",
  ])

  common_environment = [
    {
      name  = "AWS_DEFAULT_REGION"
      value = var.aws_region
    },
    {
      name  = "AWS_ENDPOINT_URL"
      value = var.ministack_endpoint == null ? "" : var.ministack_task_endpoint
    },
    {
      name  = "AWS_ACCESS_KEY_ID"
      value = var.ministack_endpoint == null ? "" : "test"
    },
    {
      name  = "AWS_SECRET_ACCESS_KEY"
      value = var.ministack_endpoint == null ? "" : "test"
    },
    {
      name  = "LOG_LEVEL"
      value = "INFO"
    },
  ]
}

resource "aws_ecr_repository" "services" {
  for_each = local.services

  name                 = "${var.project_name}/${each.key}"
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = false
  }
}

resource "aws_ecs_cluster" "this" {
  name = var.project_name
}

resource "aws_cloudwatch_log_group" "services" {
  for_each = local.services

  name              = "/ecs/${var.project_name}/${each.key}"
  retention_in_days = 7
}

resource "aws_ecs_task_definition" "services" {
  for_each = local.services

  family                   = "${var.project_name}-${each.key}"
  network_mode             = var.ecs_network_mode
  requires_compatibilities = ["EC2"]
  cpu                      = "256"
  memory                   = "512"

  container_definitions = jsonencode([
    {
      name      = each.key
      image     = "${aws_ecr_repository.services[each.key].repository_url}:${var.image_tag}"
      essential = true

      portMappings = [
        {
          containerPort = 8000
          hostPort      = 0
          protocol      = "tcp"
        }
      ]

      environment = concat(local.common_environment, [
        {
          name  = "SERVICE_NAME"
          value = each.key
        }
      ])

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.services[each.key].name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = each.key
        }
      }
    }
  ])
}

