# Inputs. Nothing secret lives here — the profile NAME is not a credential.

variable "region" {
  description = "AWS region. Locked to ap-south-1 by the portfolio-write IAM policy."
  type        = string
  default     = "ap-south-1"

  validation {
    # Fail at plan time with a clear message instead of at apply time with
    # an opaque AccessDenied from the region guardrail.
    condition     = var.region == "ap-south-1"
    error_message = "The portfolio-write policy denies regional services outside ap-south-1."
  }
}

variable "profile" {
  description = "Named AWS CLI profile. Credentials come from ~/.aws/credentials, never from this file."
  type        = string
  default     = "portfolio"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC. /16 gives 256 possible /24 subnets."
  type        = string
  default     = "10.0.0.0/16"
}

variable "subnet_cidr" {
  description = "CIDR block for the single public subnet."
  type        = string
  default     = "10.0.1.0/24"
}

variable "name_prefix" {
  description = "Prefix for the Name tag on every resource — makes teardown by tag possible."
  type        = string
  default     = "terraform-minimal"
}
