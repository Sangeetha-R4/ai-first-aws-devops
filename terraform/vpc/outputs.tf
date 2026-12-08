# Root outputs.
#
# With two environments, flat outputs like `vpc_id` become ambiguous — which
# VPC? Grouping per environment keeps the caller honest:
#   terraform output dev.vpc_id   instead of guessing.

output "dev" {
  description = "Everything the next layer needs for the dev environment."
  value = {
    vpc_id                 = module.vpc_dev.vpc_id
    vpc_cidr               = module.vpc_dev.vpc_cidr
    public_subnet_ids      = module.vpc_dev.public_subnet_ids
    private_subnet_ids     = module.vpc_dev.private_subnet_ids
    alb_security_group_id  = module.vpc_dev.alb_security_group_id
    task_security_group_id = module.vpc_dev.task_security_group_id
  }
}

# Uncomment once the prod module call exists.
output "prod" {
  description = "Everything the next layer needs for the prod environment."
  value = {
    vpc_id                 = module.vpc_prod.vpc_id
    vpc_cidr               = module.vpc_prod.vpc_cidr
    public_subnet_ids      = module.vpc_prod.public_subnet_ids
    private_subnet_ids     = module.vpc_prod.private_subnet_ids
    alb_security_group_id  = module.vpc_prod.alb_security_group_id
    task_security_group_id = module.vpc_prod.task_security_group_id
  }
}
