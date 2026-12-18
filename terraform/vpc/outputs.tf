# Root outputs.
#
# With two environments, flat outputs like `vpc_id` become ambiguous — which
# VPC? Grouping per environment keeps the caller honest:
#   terraform output -json dev | jq -r .vpc_id   instead of guessing.
# (`terraform output` takes an output NAME, not a path — `output dev.vpc_id` fails;
#  verified on Terraform 1.17.2.)

output "dev" {
  description = "Everything the next layer needs for the dev environment."
  value = {
    vpc_id                 = module.vpc_dev.vpc_id
    vpc_cidr               = module.vpc_dev.vpc_cidr
    public_subnet_ids      = module.vpc_dev.public_subnet_ids
    private_subnet_ids     = module.vpc_dev.private_subnet_ids
  }
}

# Prod is a second call of the same module (vpc/main.tf:104) — same code, different inputs.
output "prod" {
  description = "Everything the next layer needs for the prod environment."
  value = {
    vpc_id                 = module.vpc_prod.vpc_id
    vpc_cidr               = module.vpc_prod.vpc_cidr
    public_subnet_ids      = module.vpc_prod.public_subnet_ids
    private_subnet_ids     = module.vpc_prod.private_subnet_ids
  }
}