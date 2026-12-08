# Root inputs — where to connect, and as whom.
#
# These are NOT module inputs. They configure the provider block, and the
# module inherits that provider. Passing region/profile into a module is the
# classic mistake: it either errors asking for `providers = { aws = aws }`
# or silently creates a second AWS connection inside the box.

variable "region" {
  description = "AWS region. Locked to ap-south-1 by the portfolio-write IAM policy."
  type        = string
  default     = "ap-south-1"

  validation {
    condition     = var.region == "ap-south-1"
    error_message = "The portfolio-write policy denies regional services outside ap-south-1."
  }
}

variable "profile" {
  description = "Named AWS CLI profile. Credentials come from ~/.aws/credentials, never from this file."
  type        = string
  default     = "portfolio"
}
