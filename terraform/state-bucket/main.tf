# =============================================================
# STATE BUCKET — adopting existing infrastructure with `import`
# -------------------------------------------------------------
# This bucket was created by CLI in S7 and has never been managed by
# Terraform. `terraform import` fixes that WITHOUT destroying and
# recreating it — which is the whole point: a state bucket cannot be
# rebuilt without losing every other stack's state.
#
# The import sequence is always the same:
#   1. write the resource block (it must exist, even if wrong)
#   2. terraform import <address> <real-id>
#   3. terraform plan   <- now shows DRIFT: where your code disagrees
#                          with reality
#   4. fix the code until the plan is empty
#
# Step 3 is the lesson. Import does not make your config correct; it
# makes it *truthful about what it doesn't know*.
# =============================================================

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # This stack's state lives in the bucket it manages. Slightly circular,
  # which is why `prevent_destroy` below is not optional.
  backend "s3" {
    bucket         = "portfolio-tfstate-977099009814"
    key            = "state-bucket/terraform.tfstate"
    region         = "ap-south-1"
    dynamodb_table = "portfolio-tfstate-lock"
    profile        = "portfolio"
    encrypt        = true
  }
}

provider "aws" {
  region  = "ap-south-1"
  profile = "portfolio"
}

# --- 1. the bucket itself ---
resource "aws_s3_bucket" "state" {
  bucket = "portfolio-tfstate-977099009814"

  # THE most important line in this file. Without it, a mistaken
  # `terraform destroy` deletes the bucket holding every stack's state.
  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Project = "portfolio"
    Managed = "terraform"
    Purpose = "terraform-state"
  }
}

# --- 2. versioning: the one thing AWS does not enable for you ---
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

# --- 3. default encryption (SSE-S3, no KMS cost) ---
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# --- 4. block all four forms of public access ---
resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
