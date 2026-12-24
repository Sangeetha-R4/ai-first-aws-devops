moved {
  from = aws_vpc.payments-v2
  to   = module.vpc.aws_vpc.payments-v2
}

moved {
  from = aws_subnet.payments-v2-public
  to   = module.vpc.aws_subnet.payments-v2-public
}

moved {
  from = aws_subnet.payments-v2-private
  to   = module.vpc.aws_subnet.payments-v2-private
}

moved {
  from = aws_internet_gateway.payments-v2-igw
  to   = module.vpc.aws_internet_gateway.payments-v2-igw
}

moved {
  from = aws_route_table.payments-v2-public-rt
  to   = module.vpc.aws_route_table.payments-v2-public-rt
}

moved {
  from = aws_route_table.payments-v2-private-rt
  to   = module.vpc.aws_route_table.payments-v2-private-rt
}

moved {
  from = aws_route.payments-v2-public-route
  to   = module.vpc.aws_route.payments-v2-public-route
}

moved {
  from = aws_route_table_association.payments-v2-public-rta
  to   = module.vpc.aws_route_table_association.payments-v2-public-rta
}

moved {
  from = aws_route_table_association.payments-v2-private-rta
  to   = module.vpc.aws_route_table_association.payments-v2-private-rta
}
