# =============================================================
# ROOT: the two environments
# -------------------------------------------------------------
# This file owns WHERE we connect (provider) and WHICH environments
# exist (module calls). It owns no resources of its own.
#
# The module in ../modules/vpc owns WHAT gets built.
# =============================================================

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # --- BLOCK 3: remote state ---
  #
  # The bucket existed from S7. The lock table was created in terraform/bootstrap/
  # (see that directory for the chicken-and-egg explanation) and is ACTIVE with
  # hash key "LockID".
  #
  # ⚠️ The table currently lives OUTSIDE Terraform's management. `portfolio-write`
  # allows dynamodb:TagResource but not dynamodb:ListTagsOfResource, and the
  # provider reads tags back on every refresh — so any `aws_dynamodb_table`
  # resource fails here, after a successful create. The policy also carries an
  # explicit deny on iam:CreatePolicyVersion against itself, so it cannot be
  # fixed from this identity. ROOT MUST ADD dynamodb:ListTagsOfResource to
  # portfolio-write; then `terraform import` the table into bootstrap/.
  #
  # None of that blocks the BACKEND: locking only needs GetItem/PutItem/DeleteItem,
  # which are allowed.
  backend "s3" {
    bucket         = "portfolio-tfstate-977099009814"
    key            = "vpc/terraform.tfstate"
    region         = "ap-south-1"
    dynamodb_table = "portfolio-tfstate-lock"
    profile        = "portfolio"
    encrypt        = true
  }
}

provider "aws" {
  region  = var.region
  profile = var.profile
  # No credentials here. The profile NAME points at ~/.aws/credentials, which
  # is why no key material ever enters this repository.
  #
  # This provider is INHERITED by every module call below. That is why the
  # module has no provider block of its own.
}

# =============================================================
# Environment: dev  — WORKED EXAMPLE
# -------------------------------------------------------------
# Two arguments must be supplied because they have no default:
#   vpc_cidr     must be unique per environment
#   name_prefix  must be unique per environment
# `environment` is also required — it drives the Env tag.
#
# az_count and app_port are omitted deliberately: the module supplies safe
# defaults, and repeating them here would be noise.
# =============================================================
module "vpc_dev" {
  source = "../modules/vpc"

  vpc_cidr    = "10.6.0.0/16"
  name_prefix = "payments-dev"
  environment = "dev"
}

# =============================================================
# BLOCK 5 — secrets: the ARN travels, the value never does
# -------------------------------------------------------------
# Terraform state is NOT encrypted at rest by Terraform itself, and it is
# stored in S3 as plain JSON. Anything you put in a resource attribute ends
# up in that file: `value = "hunter2"` on an aws_ssm_parameter resource is a
# plaintext secret in state, readable by anyone with s3:GetObject.
#
# So do NOT create the secret with Terraform. Let the application, a rotator,
# or a one-off CLI call own the value. Terraform references the PARAMETER,
# never its contents:
#
#   CORRECT   valueFrom = aws_ssm_parameter.db_password.arn   (ARN only)
#   WRONG     value     = "hunter2"                          (in state, forever)
#
# Note there is deliberately NO `data "aws_ssm_parameter"` below. A data
# source still fetches the decrypted value and writes it into state — so the
# ARN is CONSTRUCTED from the parameter's name instead. Only the name is
# in this file, and the name is not a secret.
# =============================================================
data "aws_caller_identity" "current" {}

locals {
  db_password_parameter = "/portfolio/payments/dev/db-password"

  # Same ARN the ECS task definition will use in S13:
  #   secrets = [{ name = "DB_PASSWORD", valueFrom = local.db_password_arn }]
  # The ECS agent fetches and decrypts it at container start. Terraform never
  # sees the value, so it cannot leak into state or into a plan output.
  db_password_arn = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.db_password_parameter}"
}
module "vpc_prod" {
  source = "../modules/vpc"

  vpc_cidr    = "10.8.0.0/16"
  name_prefix = "payments-prod"
  environment = "prod"
}