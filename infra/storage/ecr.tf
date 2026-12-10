# Private registry for my Airflow image. CD pushes each build here (and to Docker
# Hub, same digest); the Airflow host pulls from here through the NAT gateway.

resource "aws_ecr_repository" "airflow" {
  # checkov:skip=CKV_AWS_136:The same image is public on Docker Hub, so a KMS key adds cost without protecting anything secret
  name                 = var.ecr_repository_name
  image_tag_mutability = "IMMUTABLE" # a tag (the Git SHA) always means the same image

  image_scanning_configuration {
    scan_on_push = true # basic scanning, free
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "airflow" {
  repository = aws_ecr_repository.airflow.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Remove untagged layers left by rebuilt images after 1 day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the 20 newest images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 20
        }
        action = { type = "expire" }
      },
    ]
  })
}
