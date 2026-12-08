# Module inputs.
#
# The rule that produced this file:
#   * a value that MUST differ per call  -> required, NO default
#   * a value with a safe default        -> optional, WITH default
#   * region / profile / provider        -> NOT here at all; the root owns them
#
# Note the absence of `region` and `profile`. A child module inherits the
# caller's provider. Declaring them here would create a second AWS connection
# and force every caller to wire `providers = { aws = aws }`.

variable "vpc_cidr" {
  description = "VPC CIDR. REQUIRED with no default: two environments that accidentally share a CIDR produce VPCs AWS will never let you peer, and nothing warns you at apply time."
  type        = string

  validation {
    # Reject overlap with the default VPC and reject malformed input at PLAN
    # time rather than at apply time.
    condition     = can(cidrhost(var.vpc_cidr, 0)) && !startswith(var.vpc_cidr, "172.31.")
    error_message = "Use a valid CIDR that does not overlap the default VPC (172.31.0.0/16)."
  }
}

variable "name_prefix" {
  description = "Prefix for every Name tag. REQUIRED with no default: duplicate prefixes make two environments indistinguishable in the console and in cost reports."
  type        = string

  validation {
    condition     = length(var.name_prefix) > 0 && length(var.name_prefix) <= 32
    error_message = "name_prefix must be 1-32 characters."
  }
}

variable "environment" {
  description = "Environment name for the Env tag (dev / prod). REQUIRED: it must vary per call, and hardcoding it inside the module is what makes a module single-tenant."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod", "lab"], var.environment)
    error_message = "environment must be one of: dev, staging, prod, lab."
  }
}

variable "az_count" {
  description = "Number of availability zones. Two is the sensible default for any VPC that must survive an AZ failure."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "Use 2 AZs (minimum for availability) or 3. ap-south-1 has exactly 3."
  }
}

variable "app_port" {
  description = "Port the container listens on. The only port the ALB may reach on the tasks."
  type        = number
  default     = 8080
}
