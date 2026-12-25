variable "vpc_cidr" {
  type        = string
  description = "Use the default cidr if no response was given"

  validation {
    condition     = can((cidrhost(var.vpc_cidr, 0)))   &&   !startswith(var.vpc_cidr,"172.31.")
    error_message = "Enter a valid cidrhost and should not start with 172.31"
  }
}
variable "az_count"{
    type = number
    description = "There are 3 azs. Each az gets a public and private subnet"
}
variable "name_prefix" {
    type = string
    description = "The name that is used in the project"
}
variable "environment" {
  type = string
  description = "Enivornment name applied to every resources environment tag "
}