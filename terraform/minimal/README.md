# Minimal VPC — Terraform learning lab

The smallest thing that proves the `init → plan → apply → destroy` loop works.

**This is deliberately throwaway.** Session 9 builds the real VPC in `../vpc/`.

## What it creates

| Resource | Detail |
|---|---|
| VPC | `10.0.0.0/16`, DNS support + hostnames enabled |
| Subnet | `10.0.1.0/24` in the first available AZ |
| Internet Gateway | attached to the VPC |
| Route table | explicit `0.0.0.0/0 → IGW` |
| Route table association | ties the subnet to that route table |

**Six resources, one dependency chain:**

```
VPC ──▶ subnet ──▶ route table association
 │
 └──▶ internet gateway ──▶ route
```

## Run it

```bash
terraform init      # download the AWS provider, create .terraform/
terraform fmt       # canonical formatting
terraform validate  # syntax + reference check, no API calls
terraform plan      # show what WOULD happen — changes nothing
terraform apply     # create it (type: yes)
```

## Verify it exists

```bash
terraform output
aws ec2 describe-vpcs --profile portfolio --region ap-south-1 \
  --filters "Name=tag:Name,Values=terraform-minimal-vpc" \
  --query "Vpcs[].[VpcId,CidrBlock,State]" --output table
```

## Destroy it — and verify

```bash
terraform destroy   # type: yes
```

```bash
aws ec2 describe-vpcs --profile portfolio --region ap-south-1 \
  --filters "Name=tag:Name,Values=terraform-minimal-vpc" \
  --query "length(Vpcs)"
```

**Must return `0`.** A "Destroy complete" message is Terraform's claim; the CLI is the proof.

## Files

| File | Contents |
|---|---|
| `main.tf` | provider + data source + all **six** resources |
| `variables.tf` | region, profile, CIDR, name prefix |
| `outputs.tf` | VPC ID, subnet ID, AZ used |

**State is local** (`terraform.tfstate`) and **gitignored**. Remote state arrives in session 10.

## Cost

**Zero.** VPCs, subnets, route tables and internet gateways are free. Nothing here is billable — which is exactly why it's the right first lab.
