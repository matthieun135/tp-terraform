terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "eu-west-3" # Paris
}

# =========================
# VPC
# =========================
resource "aws_vpc" "cloudlab" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "vpc-cloudlab"
  }
}

# =========================
# Subnets
# =========================
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.cloudlab.id
  cidr_block              = "10.0.1.0/24"
  map_public_ip_on_launch = true

  tags = { Name = "subnet-public" }
}

resource "aws_subnet" "app" {
  vpc_id     = aws_vpc.cloudlab.id
  cidr_block = "10.0.2.0/24"

  tags = { Name = "subnet-app" }
}

resource "aws_subnet" "db" {
  vpc_id     = aws_vpc.cloudlab.id
  cidr_block = "10.0.3.0/24"

  tags = { Name = "subnet-db" }
}

# =========================
# Internet Gateway
# =========================
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.cloudlab.id

  tags = {
    Name = "igw-cloudlab"
  }
}

# =========================
# Route Table Public
# =========================
resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.cloudlab.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id  = aws_internet_gateway.igw.id
  }

  tags = { Name = "public-rt" }
}

resource "aws_route_table_association" "public_assoc" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public_rt.id
}

# =========================
# Security Groups
# =========================

# Proxy SG
resource "aws_security_group" "sg_proxy" {
  name   = "sg-proxy"
  vpc_id = aws_vpc.cloudlab.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"] # idéalement ton IP
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# App SG
resource "aws_security_group" "sg_app" {
  name   = "sg-app"
  vpc_id = aws_vpc.cloudlab.id

  ingress {
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_proxy.id]
  }

  ingress {
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_proxy.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# DB SG
resource "aws_security_group" "sg_db" {
  name   = "sg-db"
  vpc_id = aws_vpc.cloudlab.id

  ingress {
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_app.id]
  }

  ingress {
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_app.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# =========================
# AMI Ubuntu
# =========================
data "aws_ami" "ubuntu" {
  most_recent = true

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  owners = ["099720109477"] # Canonical
}

# =========================
# EC2 Proxy
# =========================
resource "aws_instance" "proxy" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t2.micro"
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.sg_proxy.id]
  associate_public_ip_address = true

  user_data = <<-EOF
    #!/bin/bash
    apt update -y
    apt install nginx -y
    systemctl enable nginx
    systemctl start nginx
  EOF

  tags = { Name = "ec2-proxy" }
}

# =========================
# EC2 App
# =========================
resource "aws_instance" "app" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t2.micro"
  subnet_id              = aws_subnet.app.id
  vpc_security_group_ids = [aws_security_group.sg_app.id]

  user_data = <<-EOF
    #!/bin/bash
    apt update -y
    apt install nginx -y
    systemctl enable nginx
    systemctl start nginx

    echo "App running on 8080" > /var/www/html/index.html
  EOF

  tags = { Name = "ec2-app" }
}

# =========================
# EC2 DB (MariaDB)
# =========================
resource "aws_instance" "db" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t2.micro"
  subnet_id              = aws_subnet.db.id
  vpc_security_group_ids = [aws_security_group.sg_db.id]

  user_data = <<-EOF
    #!/bin/bash
    apt update -y
    apt install mariadb-server -y
    systemctl enable mariadb
    systemctl start mariadb

    mysql -e "CREATE DATABASE company_db;"
    mysql -e "CREATE USER 'appuser'@'10.0.%' IDENTIFIED BY 'Password123!';"
    mysql -e "GRANT ALL PRIVILEGES ON company_db.* TO 'appuser'@'10.0.%';"
    mysql -e "FLUSH PRIVILEGES;"
  EOF

  tags = { Name = "ec2-db" }
}

# =========================
# OUTPUTS
# =========================
output "proxy_public_ip" {
  value = aws_instance.proxy.public_ip
}

output "app_private_ip" {
  value = aws_instance.app.private_ip
}

output "db_private_ip" {
  value = aws_instance.db.private_ip
}
