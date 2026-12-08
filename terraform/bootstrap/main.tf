# =============================================================
# BOOTSTRAP — the state backend's own dependencies
# -------------------------------------------------------------
# This config exists because of a circular dependency:
#
#   the S3 backend needs a DynamoDB lock table
#   the lock table should be created by Terraform
#   Terraform's state lives in the S3 backend
#
# You cannot bootstrap a backend with itself. So this directory is the one
# place in the platform that keeps its OWN LOCAL STATE, and it is applied
# once. It is deliberately tiny and deliberately not part of the main root.
#
# The S3 bucket itself already exists (created by CLI in S7). This config adds
# only what is missing: the lock table.
#
# NAMING: portfolio-write allows DynamoDB actions only on
# `arn:aws:dynamodb:ap-south-1:977099009814:table/portfolio-*`.
# A table named `tf-lock` would be denied at apply time.
# =============================================================

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # NO backend block here, on purpose. This is the bootstrap.
}

provider "aws" {
  region  = "ap-south-1"
  profile = "portfolio"
}

# =============================================================
# TODO — the lock table
# -------------------------------------------------------------
# One resource: aws_dynamodb_table
#
#   name         = "portfolio-tfstate-lock"     (must match portfolio-*)
#   billing_mode = "PAY_PER_REQUEST"
#   hash_key     = "LockID"                      (Terraform requires this EXACT name)
#
#   attribute {
#     name = "LockID"
#     type = "S"
#   }
#
# Plus a couple of tags consistent with the rest of the platform:
#   Project = "portfolio", Managed = "terraform", Purpose = "state-locking"
#
# Nothing else. No range key, no secondary indexes, no provisioned capacity.
# =============================================================

resource "aws_dynamodb_table" "state_lock" {
  name         = "portfolio-tfstate-lock"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  # TAGS REMOVED 2026-12-08 — and the reason is worth keeping.
  #
  # `portfolio-write` allows dynamodb:TagResource but NOT
  # dynamodb:ListTagsOfResource. The provider writes tags, then reads them
  # back to populate tags_all — and the read is denied, so apply fails AFTER
  # the table is created and marks it tainted.
  #
  # The policy cannot be edited by this identity: it carries an explicit deny
  # on iam:CreatePolicyVersion against itself, so it cannot escalate its own
  # permissions. Adding the missing action needs the root console.
  #
  # A lock table costs pennies, so the tags are not worth blocking a session
  # over. Restore them once the policy has dynamodb:ListTagsOfResource.
}

