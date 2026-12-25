resource "aws_vpc" "payments-v2" {
  cidr_block = var.vpc_cidr

  tags = merge({Name = "vpc-${var.name_prefix}"}, {Environment = var.environment})
}
data "aws_availability_zones" "available" {
  state = "available"
}
resource "aws_subnet" "payments-v2-public" {
  vpc_id = aws_vpc.payments-v2.id
  count = var.az_count
  availability_zone = data.aws_availability_zones.available.names[count.index]
  cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index)

  tags  = merge({Name : "${var.name_prefix}-public-subnet${count.index}"}, {Environment = var.environment})
}
resource "aws_subnet" "payments-v2-private" {
  vpc_id = aws_vpc.payments-v2.id
  count = var.az_count
  availability_zone = data.aws_availability_zones.available.names[count.index]
  cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index + var.az_count)

  tags  = merge({Name : "${var.name_prefix}-private-subnet${count.index}"}, {Environment = var.environment})
  }
resource "aws_internet_gateway" "payments-v2-igw" {
  vpc_id = aws_vpc.payments-v2.id

  tags = merge({Name = "${var.name_prefix}-igw"}, {Environment = var.environment})
}
resource "aws_route_table" "payments-v2-public-rt" {
  vpc_id = aws_vpc.payments-v2.id

  tags = merge({Name = "${var.name_prefix}-public-rt"}, {Environment = var.environment})
}
resource "aws_route_table" "payments-v2-private-rt" {
  vpc_id = aws_vpc.payments-v2.id

  tags = merge({Name = "${var.name_prefix}-private-rt"}, {Environment = var.environment})
}
resource "aws_route" "payments-v2-public-route" {
  route_table_id = aws_route_table.payments-v2-public-rt.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id = aws_internet_gateway.payments-v2-igw.id
}
resource "aws_route_table_association" "payments-v2-public-rta" {
  count = var.az_count
  subnet_id      = aws_subnet.payments-v2-public[count.index].id
  route_table_id = aws_route_table.payments-v2-public-rt.id
}
resource "aws_route_table_association" "payments-v2-private-rta" {
  count = var.az_count
  subnet_id      = aws_subnet.payments-v2-private[count.index].id
  route_table_id = aws_route_table.payments-v2-private-rt.id
}