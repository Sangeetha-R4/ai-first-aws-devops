# =============================================================
# terraform block — settings for Terraform itself
# =============================================================
terraform {
  # Pin the CLI floor. Without this, an old binary may run code it
  # doesn't understand and fail in confusing ways.
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # ~> 6.0 means ">= 6.0, < 7.0" — allow patch and minor, refuse major.
      # A major provider bump can rename or remove arguments.
      version = "~> 6.0"
    }
  }
}

# =============================================================
# provider — which account and which region
# =============================================================
provider "aws" {
  region  = var.region
  profile = var.profile
  # No keys here. The profile name makes Terraform read ~/.aws/credentials.
  # This is why the named profile matters: credentials never enter the repo.
}

# =============================================================
# data — read something that already exists
# =============================================================
# A data source CREATES nothing. It asks AWS a question at plan time.
# Here: "which AZs are available in this region?"
data "aws_availability_zones" "available" {
  state = "available"
}

# =============================================================
# resource 1 — the VPC
# =============================================================
resource "aws_vpc" "main" {
  cidr_block = var.vpc_cidr

  # Without DNS hostnames, an RDS instance or EC2 with a public IP
  # will not get a resolvable DNS name. Enable both in any real VPC.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name    = "${var.name_prefix}-vpc"
    Project = "portfolio"
    Env     = "lab"
    Managed = "terraform"
  }
}

# =============================================================
# resource 2 — the subnet
# =============================================================
# cidrsubnet() is a Terraform function: split 10.0.0.0/16 into /24s and
# take index 1, giving 10.0.1.0/24. Index 0 would be 10.0.0.0/24.
resource "aws_subnet" "public" {
  # Reference, not an ID. Terraform reads this as a dependency edge:
  # "this cannot exist until aws_vpc.main exists."
  vpc_id = aws_vpc.main.id

  cidr_block = var.subnet_cidr
  # First AZ returned by the data source — avoids hardcoding ap-south-1a,
  # which may not exist in another region.
  availability_zone = data.aws_availability_zones.available.names[0]

  # Auto-assign a public IP on launch. Corroborating evidence of "public",
  # but the ROUTE TABLE is what actually decides it.
  map_public_ip_on_launch = true

  tags = {
    Name    = "${var.name_prefix}-subnet-public"
    Project = "portfolio"
    Env     = "lab"
    Managed = "terraform"
  }
}

# =============================================================
# resource 3 — the internet gateway
# =============================================================
# An IGW is what makes a subnet public. Without one attached, no route
# to 0.0.0.0/0 can point anywhere useful.
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name    = "${var.name_prefix}-igw"
    Project = "portfolio"
    Env     = "lab"
    Managed = "terraform"
  }
}

# =============================================================
# resource 4 — the route table
# =============================================================
# A fresh route table always contains the implicit "local" route for the
# VPC CIDR. You only add the default route.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name    = "${var.name_prefix}-rt-public"
    Project = "portfolio"
    Env     = "lab"
    Managed = "terraform"
  }
}

resource "aws_route" "default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  # THIS is the line that makes the subnet public.
  gateway_id = aws_internet_gateway.main.id
}

# =============================================================
# resource 5 — the association
# =============================================================
# A route table with no association does nothing. Without this, the subnet
# would silently fall back to the VPC's MAIN route table instead.
resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}
