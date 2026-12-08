# Inputs. Nothing secret lives here — the profile NAME is not a credential.

variable "region" {
  description = "AWS region. Locked to ap-south-1 by the portfolio-write IAM policy."
  type        = string
  default     = "ap-south-1"

  validation {
    # Fail at plan time with a readable message instead of an opaque
    # AccessDenied at apply time from the region guardrail.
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
  description = "VPC CIDR. Must NOT overlap the default VPC's 172.31.0.0/16 — overlapping ranges can never be peered."
  type        = string
  default     = "10.0.0.0/16"

  validation {
    # Guard the permanent decision. A CIDR that touches 172.31/16 would
    # block peering forever, and the failure would only surface much later.
    # can(cidrhost(...)) also rejects anything that isn't a valid CIDR.
    condition     = can(cidrhost(var.vpc_cidr, 0)) && !startswith(var.vpc_cidr, "172.31.")
    error_message = "Use a valid CIDR that does not overlap the default VPC (172.31.0.0/16)."
  }
}

variable "az_count" {
  description = "Number of availability zones. The ticket requires two."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "Use 2 AZs (the ticket minimum for availability) or 3. ap-south-1 has exactly 3."
  }
}

variable "app_port" {
  description = "Port the container listens on. The only port the ALB may reach on the tasks."
  type        = number
  default     = 8080
}

variable "name_prefix" {
  description = "Prefix for the Name tag on every resource — makes teardown and cost filtering possible."
  type        = string
  default     = "payments"
}
