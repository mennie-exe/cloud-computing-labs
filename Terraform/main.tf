
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
  }
}

provider "aws" {
  region     = "us-east-1"
  access_key = "test"
  secret_key = "test"

  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
  s3_use_path_style           = true

  endpoints {
    s3          = "http://localhost:4566"
    ec2         = "http://localhost:4566"
    iam         = "http://localhost:4566"
    ecr         = "http://localhost:4566"
    ecs         = "http://localhost:4566"
    elasticache = "http://localhost:4566"
  }
}


variable "owner_id" {
  description = "Unique owner identifier"
  type        = string
}

variable "ecr_image_url" {
  description = "ECR image URL for the server container"
  type        = string
}

locals {
  owner_id = "cis-${var.owner_id}"
}

resource "aws_s3_bucket" "photos" {
  bucket = "${local.owner_id}-tf-photos"

  tags = {
    Project    = local.owner_id
    CostCenter = local.owner_id
  }
}

resource "aws_s3_bucket_versioning" "photos_versioning" {
  bucket = aws_s3_bucket.photos.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name       = "${local.owner_id}-vpc"
    CostCenter = local.owner_id
  }
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name       = "${local.owner_id}-igw"
    CostCenter = local.owner_id
  }
}

# Public Route Table for the web subnet
resource "aws_route_table" "web" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name       = "${local.owner_id}-web-route-table"
    CostCenter = local.owner_id
  }
}

resource "aws_subnet" "web" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "us-east-1a"
  map_public_ip_on_launch = true

  tags = {
    Name       = "${local.owner_id}-web-subnet"
    CostCenter = local.owner_id
  }
}

# Associate the public route table with the web subnet
resource "aws_route_table_association" "web" {
  subnet_id      = aws_subnet.web.id
  route_table_id = aws_route_table.web.id
}

resource "aws_subnet" "db" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "us-east-1a"

  tags = {
    Name       = "${local.owner_id}-db-subnet"
    CostCenter = local.owner_id
  }
}

resource "aws_security_group" "web" {
  name        = "${local.owner_id}-web-sg"
  description = "Allow web traffic"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "App port"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    CostCenter = local.owner_id
  }
}

resource "aws_security_group" "redis" {
  name        = "${local.owner_id}-redis-sg"
  description = "Allow Redis traffic from web application"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Redis from web application"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    CostCenter = local.owner_id
  }
}

resource "aws_elasticache_subnet_group" "redis" {
  name = "${local.owner_id}-redis-subnet-group"

  subnet_ids = [
    aws_subnet.db.id
  ]

  tags = {
    CostCenter = local.owner_id
  }
}

resource "aws_elasticache_cluster" "redis" {
  cluster_id           = "${local.owner_id}-redis"
  engine               = "redis"
  engine_version       = "7.1"
  node_type            = "cache.t3.micro"
  num_cache_nodes      = 1
  parameter_group_name = "default.redis7"
  port                 = 6379

  subnet_group_name = aws_elasticache_subnet_group.redis.name

  security_group_ids = [
    aws_security_group.redis.id
  ]
}

data "external" "redis_container" {
  depends_on = [aws_elasticache_cluster.redis]

  program = [
    "powershell",
    "-NoProfile",
    "-ExecutionPolicy",
    "Bypass",
    "-File",
    "${path.module}/get-redis-container.ps1"
  ]

  query = {
    cluster_id = aws_elasticache_cluster.redis.cluster_id
  }
}


resource "aws_iam_role" "ecs_execution" {
  name = "${local.owner_id}-ecs-execution"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "ecs_task" {
  name = "${local.owner_id}-ecs-task"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "s3_access" {
  name = "${local.owner_id}-s3-access"
  role = aws_iam_role.ecs_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "${aws_s3_bucket.photos.arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.photos.arn
      }
    ]
  })
}

resource "aws_ecs_cluster" "main" {
  name = "${local.owner_id}-cluster"
}

resource "aws_ecs_task_definition" "server" {
  family                   = "${local.owner_id}-server-task"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  container_definitions = jsonencode([
    {
      name      = "server"
      image     = var.ecr_image_url
      essential = true

      portMappings = [{
        containerPort = 8080
        protocol      = "tcp"
      }]

      environment = [
        { name = "PORT", value = "8080" },
        {
          name  = "REDIS_URL"
          value = "redis://${data.external.redis_container.result.address}:${aws_elasticache_cluster.redis.port}"
        },
        { name = "S3_BUCKET", value = aws_s3_bucket.photos.bucket },
        { name = "AWS_REGION", value = "us-east-1" },
        { name = "S3_ENDPOINT", value = "http://host.docker.internal:4566" },
        { name = "AWS_ACCESS_KEY_ID", value = "test" },
        { name = "AWS_SECRET_ACCESS_KEY", value = "test" }
      ]
    }
  ])
}

resource "aws_ecs_service" "server" {
  name            = "${local.owner_id}-server-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.server.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = [aws_subnet.web.id]
    security_groups  = [aws_security_group.web.id]
    assign_public_ip = true
  }

  depends_on = [aws_iam_role_policy_attachment.ecs_execution]
}

output "vpc_id" {
  description = "ID of the project VPC"
  value       = aws_vpc.main.id
}

output "photos_bucket_name" {
  description = "S3 bucket for website images"
  value       = aws_s3_bucket.photos.bucket
}

output "redis_security_group_id" {
  description = "Security Group for Redis"
  value       = aws_security_group.redis.id
}

output "redis_endpoint" {
  description = "Redis endpoint address"
  value       = aws_elasticache_cluster.redis.cache_nodes[0].address
}

output "ecs_cluster_name" {
  description = "ECS cluster name"
  value       = aws_ecs_cluster.main.name
}

output "ecs_service_name" {
  description = "ECS service name"
  value       = aws_ecs_service.server.name
}

output "website_url" {
  description = "Local URL to access the website"
  value       = "http://localhost:8080"
}
