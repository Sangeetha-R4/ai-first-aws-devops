output "vpc_id" {
  description = "ID of the VPC"
  value = aws_vpc.payments-v2.id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets, one per AZ"
  value = aws_subnet.payments-v2-public[*].id
}

output "private_subnet_ids" {
  description = "IDs of the private subnets, one per AZ"
  value = aws_subnet.payments-v2-private[*].id
}
