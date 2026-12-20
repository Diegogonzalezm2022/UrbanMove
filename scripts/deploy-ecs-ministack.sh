#!/usr/bin/env bash

set -euo pipefail

readonly project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly terraform_dir="${project_root}/infra/ecs"
readonly ministack_endpoint="${MINISTACK_ENDPOINT:-http://localhost:4566}"
readonly ministack_task_endpoint="${MINISTACK_TASK_ENDPOINT:-http://ministack:4566}"
readonly aws_region="${AWS_DEFAULT_REGION:-us-east-1}"
readonly image_tag="${IMAGE_TAG:-dev}"
readonly project_name="${PROJECT_NAME:-urbanmove}"
readonly desired_count="${DESIRED_COUNT:-1}"
readonly services=(identity profiles reservations rides)

registry_host="${MINISTACK_REGISTRY:-${ministack_endpoint#http://}}"
registry_host="${registry_host#https://}"

export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-test}"
export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-test}"
export AWS_DEFAULT_REGION="${aws_region}"

cd "${project_root}"

docker compose up -d ministack
docker compose --profile images build "${services[@]}"

terraform -chdir="${terraform_dir}" init -backend=false

terraform -chdir="${terraform_dir}" apply -auto-approve \
  -var="project_name=${project_name}" \
  -var="ministack_endpoint=${ministack_endpoint}" \
  -var="ministack_task_endpoint=${ministack_task_endpoint}" \
  -var="image_tag=${image_tag}" \
  -target=aws_ecr_repository.services

aws ecr get-login-password --endpoint-url "${ministack_endpoint}" \
  | docker login --username AWS --password-stdin "${registry_host}"

for service in "${services[@]}"; do
  repository_name="${project_name}/${service}"
  local_image="${registry_host}/${repository_name}:${image_tag}"
  docker tag "urbanmove/${service}:${image_tag}" "${local_image}"
  docker push "${local_image}"
done

terraform -chdir="${terraform_dir}" apply -auto-approve \
  -var="project_name=${project_name}" \
  -var="ministack_endpoint=${ministack_endpoint}" \
  -var="ministack_task_endpoint=${ministack_task_endpoint}" \
  -var="desired_count=${desired_count}" \
  -var="image_tag=${image_tag}"

for service in "${services[@]}"; do
  service_name="${project_name}-${service}"
  task_definition="${project_name}-${service}"

  if aws ecs describe-services \
    --cluster "${project_name}" \
    --services "${service_name}" \
    --endpoint-url "${ministack_endpoint}" \
    --query 'services[0].serviceArn' \
    --output text 2>/dev/null | grep -q '^arn:'; then
    aws ecs update-service \
      --cluster "${project_name}" \
      --service "${service_name}" \
      --task-definition "${task_definition}" \
      --desired-count "${desired_count}" \
      --force-new-deployment \
      --endpoint-url "${ministack_endpoint}" >/dev/null
  else
    aws ecs create-service \
      --cluster "${project_name}" \
      --service-name "${service_name}" \
      --task-definition "${task_definition}" \
      --desired-count "${desired_count}" \
      --launch-type EC2 \
      --endpoint-url "${ministack_endpoint}" >/dev/null
  fi
done

echo "ECS MiniStack deployment completed."
