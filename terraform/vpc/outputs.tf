# Outputs are how the next layer consumes this VPC.
# S13 (ECS) will read these instead of hardcoding IDs.

output "vpc_id" {
  description = "The payments VPC."
  value       = aws_vpc.payments.id
}

output "vpc_cidr" {
  description = "The VPC CIDR — checked to be outside the default VPC's 172.31.0.0/16."
  value       = aws_vpc.payments.cidr_block
}

output "azs_used" {
  description = "The two AZs Terraform actually picked, not the ones typed by hand."
  value       = local.azs
}

# --- TODO 2 / 3: uncomment when aws_subnet.public / .private exist ---
# output "public_subnet_ids" {
#   description = "Public tier, one per AZ. The ALB lives here."
#   value       = aws_subnet.public[*].id
# }
# output "private_subnet_ids" {
#   description = "Private tier, one per AZ. ECS tasks live here."
#   value       = aws_subnet.private[*].id
# }
# output "public_subnet_cidrs" {
#   description = "Derived with cidrsubnet() from the VPC CIDR."
#   value       = aws_subnet.public[*].cidr_block
# }
# output "private_subnet_cidrs" {
#   description = "Derived with cidrsubnet() from the VPC CIDR."
#   value       = aws_subnet.private[*].cidr_block
# }

# --- TODO 4: uncomment when aws_internet_gateway.payments exists ---
# output "internet_gateway_id" {
#   description = "The only path to the internet. Public route table points here; the private one does not."
#   value       = aws_internet_gateway.payments.id
# }

# --- TODO 5 / 6: uncomment when the route tables exist ---
# output "public_route_table_id" {
#   description = "Has 0.0.0.0/0 -> IGW. This is what makes the public tier public."
#   value       = aws_route_table.public.id
# }
# output "private_route_table_id" {
#   description = "Has NO 0.0.0.0/0 route. This is what makes the private tier unreachable."
#   value       = aws_route_table.private.id
# }

# --- TODO 7: uncomment when the security groups exist ---
# output "alb_security_group_id" {
#   description = "Attach to the ALB in S13."
#   value       = aws_security_group.alb.id
# }
# output "task_security_group_id" {
#   description = "Attach to the ECS service/tasks in S13. Ingress is ALB-only by reference."
#   value       = aws_security_group.task.id
# }
