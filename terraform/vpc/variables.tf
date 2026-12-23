variable "vpc_cidr" {
  type        = string
  default     = "10.0.0.0/16"
  description = "Use the default cidr if no response was given"

  validation {
    condition     = can((cidrhost(var.vpc_cidr, 0)))   &&   !startswith(var.vpc_cidr,"172.31.")
    error_message = "Enter a valid cidrhost and should not start with 172.31"
  }
}
variable "az_count"{
    type = number
    default = 3
    description = "There are 3 azs. Each az gets a public and private subnet"
}
locals {
  common_tags = {
    Project = "portfolio"
    Environment = "dev"
    ManagedBy = "terraform"
    CostCentre = "Finance"
    Owner = "Sang"
    Ticket = "NET-4127"
  }
}

