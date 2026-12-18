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

output "public_subnet_ids" {
  description = "Public tier, one per AZ. The ALB lives here."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "Private tier, one per AZ. ECS tasks live here."
  value       = aws_subnet.private[*].id
}
