# Outputs. Printed after apply, and readable later with `terraform output`.

output "vpc_id" {
  description = "ID of the created VPC."
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC."
  value       = aws_vpc.main.cidr_block
}

output "subnet_id" {
  description = "ID of the public subnet."
  value       = aws_subnet.public.id
}

output "subnet_cidr" {
  description = "CIDR block of the public subnet."
  value       = aws_subnet.public.cidr_block
}

output "availability_zone" {
  description = "AZ the subnet landed in, resolved from the data source rather than hardcoded."
  value       = aws_subnet.public.availability_zone
}

output "internet_gateway_id" {
  description = "ID of the internet gateway attached to the VPC."
  value       = aws_internet_gateway.main.id
}

output "route_table_id" {
  description = "ID of the public route table."
  value       = aws_route_table.public.id
}

output "verify_command" {
  description = "Copy-paste command to prove from the AWS CLI that the VPC really exists."
  value       = "aws ec2 describe-vpcs --profile ${var.profile} --region ${var.region} --filters \"Name=tag:Name,Values=${var.name_prefix}-vpc\" --query \"Vpcs[].[VpcId,CidrBlock,State]\" --output table"
}
