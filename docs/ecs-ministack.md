# ECS local con MiniStack

El Compose raíz levanta únicamente MiniStack. Los servicios `identity`, `profiles`, `reservations` y `rides` tienen el perfil `images`: se construyen como imágenes Docker, pero sus contenedores los crea ECS dentro de MiniStack.

## Despliegue

Los Dockerfiles deben arrancar sus servidores HTTP en el puerto `8000`. Después:

```bash
./scripts/deploy-ecs-ministack.sh
```

El script:

1. Levanta MiniStack con acceso al socket Docker.
2. Construye las cuatro imágenes con `docker compose --profile images build`.
3. Crea los repositorios ECR emulados.
4. Publica las imágenes en el registry Docker de MiniStack (`localhost:4566`).
5. Aplica el cluster ECS, las Task Definitions y los logs con Terraform.
6. Crea o actualiza un ECS Service por microservicio con AWS CLI.

Variables opcionales:

```bash
IMAGE_TAG=abc123 \
MINISTACK_ENDPOINT=http://localhost:4566 \
MINISTACK_TASK_ENDPOINT=http://ministack:4566 \
./scripts/deploy-ecs-ministack.sh
```

`MINISTACK_ENDPOINT` es el endpoint accesible desde el host. `MINISTACK_TASK_ENDPOINT` es el endpoint accesible desde los contenedores ECS en la red `urbanmove_default`; no deben confundirse.

El `repositoryUri` que devuelve ECR conserva el formato de AWS (`*.dkr.ecr.*.amazonaws.com`). Para el `docker push`, el script usa el registry local de MiniStack. ECS MiniStack resuelve internamente la imagen del ECR emulado.

Los ECS Services se crean mediante AWS CLI porque el provider AWS `5.100.0` intenta leer una `networkConfiguration` nula que MiniStack no devuelve para tareas `EC2` con red `bridge`, provocando un panic en `aws_ecs_service`. Las Task Definitions y el resto de recursos siguen gestionándose con Terraform.

## Terraform

La infraestructura está en [`infra/ecs`](../infra/ecs/). Para validar sin desplegar:

```bash
terraform -chdir=infra/ecs init -backend=false
terraform -chdir=infra/ecs validate
```

La misma configuración puede apuntar a AWS real dejando `ministack_endpoint` en `null` y proporcionando IAM, ECR y red según el entorno cloud. La ejecución local usa `EC2` como compatibilidad de ECS emulado y la red Docker `urbanmove_default`.
