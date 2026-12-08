# =============================================================
# TICKET: isolated VPC for the `payments` service
# -------------------------------------------------------------
# YOU WRITE THE RESOURCES. The blocks below marked TODO are yours.
# Everything above them is scaffolding you already did in S8.
#
# Constraints:
#   * must NOT overlap the default VPC (172.31.0.0/16)
#   * must NOT disturb the default VPC -> never reference it
#   * two AZs
#   * public tier   -> holds the ALB, reachable from the internet
#   * private tier  -> tasks here are NOT internet-reachable
#   * security groups reference EACH OTHER, never CIDRs
#   * everything tagged for cost allocation
#
# Look things up in the registry docs:
#   https://registry.terraform.io/providers/hashicorp/aws/latest/docs
# Or ask Terraform itself:  terraform providers schema -json
# =============================================================

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region  = var.region
  profile = var.profile
}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # Two AZs, taken from AWS rather than typed by hand.
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # One map merged into every resource. The ticket requires tagging for
  # cost allocation; a single source means nothing can be missed.
  common_tags = {
    Project    = "portfolio"
    Env        = "lab"
    Managed    = "terraform"
    Service    = "payments"
    CostCenter = "portfolio-lab"
    Ticket     = "S9-isolated-vpc"
  }
}

# =============================================================
# 1. The VPC  — WORKED EXAMPLE (the other 7 blocks are yours)
# -------------------------------------------------------------
# Note what is NOT here: no region, no credentials. Those belong to the
# provider block. A resource describes the thing; the provider describes
# where it goes and who pays.
# =============================================================
resource "aws_vpc" "payments" {
  # var.vpc_cidr, not a literal — so the address plan lives in one place
  # and cidrsubnet() below can derive subnets from the same value.
  cidr_block = var.vpc_cidr

  # Both must be true for anything that resolves names: RDS endpoints,
  # ECS task DNS, VPC endpoints. `enable_dns_hostnames` additionally gives
  # instances a DNS name instead of only an IP.
  enable_dns_support   = true
  enable_dns_hostnames = true

  # merge() spreads the shared map and adds Name on top. One literal here,
  # no repeated Project/Env/Managed keys on 20 resources.
  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-vpc"
  })

}



# =============================================================
# TODO 2 — public tier: TWO subnets, one per AZ
# -------------------------------------------------------------
# Use count = var.az_count.
# CIDR: derive it — don't type four literals. cidrsubnet(var.vpc_cidr, 8, count.index)
#       gives /24s at index 0 and 1.
# AZ:   local.azs[count.index]
# These subnets must hand out public IPs.
# Tags: Name "${var.name_prefix}-public-${local.azs[count.index]}", plus Tier = "public"
# =============================================================
resource "aws_subnet" "public" {
  count                   = var.az_count
  vpc_id                  = aws_vpc.payments.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-public-${local.azs[count.index]}"
    Tier = "public"
  })

}

# =============================================================
# TODO 3 — private tier: TWO subnets, one per AZ
# -------------------------------------------------------------
# Same shape as TODO 2, but the indices must continue where public stopped
# so the two tiers can never receive the same /24.
# These subnets must NOT hand out public IPs.
# Tags: Tier = "private"
# =============================================================
resource "aws_subnet" "private" {
  count                   = var.az_count
  vpc_id                  = aws_vpc.payments.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index + var.az_count)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-private-${local.azs[count.index]}"
    Tier = "private"
  })

}

# =============================================================
# TODO 4 — internet gateway
# -------------------------------------------------------------
# One per VPC. Attaches to the VPC. Name it "${var.name_prefix}-igw".
# =============================================================
resource "aws_internet_gateway" "payments" {
  vpc_id = aws_vpc.payments.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-igw"
  })
}


# =============================================================
# TODO 5 — public route table, the default route, and two associations
# -------------------------------------------------------------
# This is the block that MAKES the public tier public.
# Three resources: aws_route_table, aws_route (destination 0.0.0.0/0 ->
# the internet gateway), and aws_route_table_association with count.
# =============================================================
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.payments.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-public-rt"
  })
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.payments.id
}

resource "aws_route_table_association" "public" {
  count = var.az_count

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# =============================================================
# TODO 6 — private route table and two associations
# -------------------------------------------------------------
# Requirement: this tier must not be internet-reachable, and there is no
# NAT Gateway budget. What does that mean for the routes in this table?
#
# Two resources: aws_route_table and aws_route_table_association.
# =============================================================
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.payments.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-private-rt"
  })
}

resource "aws_route_table_association" "private" {
  count = var.az_count

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}


# =============================================================
# TODO 7 — two security groups
# -------------------------------------------------------------
# Two empty containers only: aws_security_group.alb and aws_security_group.task.
# Put the rules in separate resources (TODO 8) — inline ingress/egress
# blocks are deprecated in provider v6.
# =============================================================

resource "aws_security_group" "alb" {
  name   = "${var.name_prefix}-alb"
  vpc_id = aws_vpc.payments.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-alb"
    Tier = "public"
  })
}

resource "aws_security_group" "task" {
  name   = "${var.name_prefix}-task"
  vpc_id = aws_vpc.payments.id

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-task"
    Tier = "private"
  })
}

# =============================================================
# TODO 8 — five rules, all by SG reference
# -------------------------------------------------------------
# Note: these are aws_vpc_security_group_ingress_rule and
# aws_vpc_security_group_egress_rule — NOT inline blocks.
#
#   alb inbound   443 from 0.0.0.0/0
#   alb inbound    80 from 0.0.0.0/0
#   alb outbound   var.app_port  -> referenced_security_group_id = the TASK sg
#   task inbound   var.app_port  -> referenced_security_group_id = the ALB sg
#   task outbound  all (ip_protocol "-1")
#
# The argument that carries the reference is `referenced_security_group_id`.
# `cidr_ipv4` is a DIFFERENT argument — do not use it for these.
# =============================================================

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-alb-https"
  })
}
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-alb-http"
  })
}
resource "aws_vpc_security_group_egress_rule" "alb_to_task" {
  security_group_id            = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
  referenced_security_group_id = aws_security_group.task.id
  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-alb-to-task"
  })
}
resource "aws_vpc_security_group_ingress_rule" "task_from_alb" {
  security_group_id            = aws_security_group.task.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
  referenced_security_group_id = aws_security_group.alb.id
  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-task-from-alb"
  })
}
resource "aws_vpc_security_group_egress_rule" "task_all" {
  security_group_id = aws_security_group.task.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-task-egress"
  })
}
