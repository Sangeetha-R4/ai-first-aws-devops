#Terraform 
terraform {
  required_version = "v1.17.2"
  required_providers {
    aws = {
      source = "registry.terraform.io/hashicorp/aws"
      version = "~> 6.0"
    }
  }
  backend "s3" {
    bucket         = "portfolio-tfstate-977099009814"
    key            = "rebuild/terraform.tfstate"
    region         = "ap-south-1"
    encrypt        = true
    dynamodb_table = "portfolio-tfstate-lock"
    profile        = "portfolio"
  }
}
provider "aws" {
   region  = "ap-south-1"
   profile = "portfolio"

   default_tags {
    tags = local.common_tags
   }
}
module "vpc" {
  source   = "../modules/vpc"
  for_each = {
    dev  = { vpc_cidr = "10.0.0.0/16", az_count = 3, name_prefix = "payments-v2" }
    # prod = { vpc_cidr = "10.8.0.0/16", az_count = 3, name_prefix = "payments-v2-prod" }
  }

  vpc_cidr    = each.value.vpc_cidr
  az_count    = each.value.az_count
  name_prefix = each.value.name_prefix
  environment = each.key
}
