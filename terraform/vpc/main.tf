#Terraform 
terraform {
  required_version = "v1.17.2"
  required_providers {
    aws = {
      source = "registry.terraform.io/hashicorp/aws"
      version = "~> 6.0"
    }
  }
}
provider "aws" {
   region  = "ap-south-1"
   profile = "portfolio"

   default_tags {
    tags = local.common_tags
   }
}
resource "aws_vpc" "payments-v2" {
  cidr_block = "10.0.0.0/16"

  tags = {
    Name = "vpc-payments-v2"
  }
}
data "aws_availability_zones" "available" {
  state = "available"
}
resource "aws_subnet" "payments-v2-public" {
  vpc_id = aws_vpc.payments-v2.id
  count = var.az_count
  availability_zone = data.aws_availability_zones.available.names[count.index]
  cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index)

  tags  = {
   Name : "payments-v2-public-subnet${count.index}"
  }
}
resource "aws_subnet" "payments-v2-private" {
  vpc_id = aws_vpc.payments-v2.id
  count = var.az_count
  availability_zone = data.aws_availability_zones.available.names[count.index]
  cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index + var.az_count)

  tags  = {
   Name : "payments-v2-private-subnet${count.index}"
  }
}
resource "aws_internet_gateway" "payments-v2-igw" {
  vpc_id = aws_vpc.payments-v2.id

  tags = {
    Name = "payments-v2-igw"
  }
}
resource "aws_route_table" "payments-v2-public-rt" {
  vpc_id = aws_vpc.payments-v2.id

  tags = {
    Name = "payments-v2-public-rt"
  }
}
resource "aws_route_table" "payments-v2-private-rt" {
  vpc_id = aws_vpc.payments-v2.id

  tags = {
    Name = "payments-v2-private-rt"
  }
}
resource "aws_route" "payments-v2-public-route" {
  route_table_id = aws_route_table.payments-v2-public-rt.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id = aws_internet_gateway.payments-v2-igw.id
}
resource "aws_route_table_association" "payments-v2-public-rta" {
  count = var.az_count
  subnet_id      = aws_subnet.payments-v2-public[count.index].id
  route_table_id = aws_route_table.payments-v2-public-rt.id
}
resource "aws_route_table_association" "payments-v2-private-rta" {
  count = var.az_count
  subnet_id      = aws_subnet.payments-v2-private[count.index].id
  route_table_id = aws_route_table.payments-v2-private-rt.id
}


