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

# There is deliberately NO `profile` variable.
#
# It was used exactly once — in the provider block — and had no validation to
# attach. A variable used once is indirection without benefit; the literal is
# clearer. `region` stays a variable because the SSM ARN needs the same
# string, and two copies of a value that must agree will eventually disagree.
