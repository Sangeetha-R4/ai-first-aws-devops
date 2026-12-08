# `terraform/vpc/` — isolated VPC for the `payments` service

Brownfield ticket: the account already has a **default VPC** (`172.31.0.0/16`) holding live workloads. This configuration adds a **separate, isolated** VPC for a new service and never references the default one.

**20 resources.** No NAT Gateway. Nothing here costs money.

---

## Address plan

| | CIDR | AZ | Purpose |
|---|---|---|---|
| VPC | `10.0.0.0/16` | — | 65,536 addresses, clear of `172.31.0.0/16` |
| public-1 | `10.0.0.0/24` | AZ-a | ALB |
| public-2 | `10.0.1.0/24` | AZ-b | ALB |
| private-1 | `10.0.2.0/24` | AZ-a | ECS tasks |
| private-2 | `10.0.3.0/24` | AZ-b | ECS tasks |

Subnets are derived with `cidrsubnet(var.vpc_cidr, 8, N)` — `/16` plus 8 bits = `/24`. Indices 0–1 are public, 2–3 private, so the two tiers can never be handed the same block.

**251 usable per subnet** (AWS reserves 5: network, VPC router, DNS, future, broadcast).

**Why `10.0.0.0/16`:** the one decision that cannot be changed later. Overlapping CIDRs can never be peered, so a range collision today is a permanent constraint tomorrow. `variables.tf` rejects anything starting `172.31.`.

---

## Routing — the part that makes a tier public or private

```
public route table    0.0.0.0/0 → igw    ← this single route makes it public
private route table   (no routes)        ← this absence makes it private
```

Both route tables always contain the implicit `local` route AWS adds for the VPC CIDR. Nothing else needs adding to reach intra-VPC addresses.

**`map_public_ip_on_launch`** is set `true` only on public subnets, but it is **corroboration, not the mechanism**. A subnet with a public IP and no IGW route is still unreachable. The route table decides.

### Deliberately absent: NAT

With no NAT Gateway and no `0.0.0.0/0` route, the private tier cannot reach the internet. That satisfies "not internet-reachable", but it has a cost that surfaces in **S13**:

> An ECS task in the private tier cannot pull its image from ECR, write logs to CloudWatch, or read from S3 over the internet.

The fix is **VPC endpoints** (`ecr.api`, `ecr.dkr`, `s3` gateway, `logs`) or a NAT Gateway at roughly **$33/month per AZ**. That decision belongs to the deployment session — this one only builds the network.

---

## Security groups — referenced, never CIDR'd

```
internet ──443/80──► [sg-alb] ──app_port──► [sg-task]
                        ▲                      │
                        └──── by reference ────┘
```

| Group | Inbound | Outbound |
|---|---|---|
| `sg-alb` | `443`, `80` from `0.0.0.0/0` | `app_port` to **`sg-task`** |
| `sg-task` | `app_port` from **`sg-alb`** | all (no internet route exists) |

**The `task` group has no CIDR rule at all.** Its only inbound rule names the ALB security group. That means:

- re-addressing the private subnet cannot break it
- a host inside the private subnet range that is *not* the ALB still cannot reach the tasks

Rules live in separate `aws_vpc_security_group_ingress_rule` / `_egress_rule` resources because inline `ingress`/`egress` blocks are deprecated in provider v6.

---

## Files

| File | Contents |
|---|---|
| `main.tf` | terraform block, provider, AZ data source, VPC, 4 subnets, IGW, 2 route tables, route, 4 associations, 2 SGs, 5 rules |
| `variables.tf` | region, profile, CIDRs, `az_count`, `app_port`, `name_prefix` — with validation |
| `outputs.tf` | IDs and CIDRs for S13 to consume |
| `.terraform.lock.hcl` | committed — pins the provider version and checksums |

State is local and **gitignored**. Remote state and locking arrive in **S10**.

---

## How to verify it after applying

```bash
# VPC exists and does not touch the default VPC
aws ec2 describe-vpcs --profile portfolio --region ap-south-1 \
  --query "Vpcs[?Tags[?Key=='Service']|[?Value=='payments']].{id:VpcId,cidr:CidrBlock}"

# Four subnets, two with public IPs on launch, two without
aws ec2 describe-subnets --profile portfolio --region ap-south-1 \
  --query "Subnets[?VpcId=='<vpc-id>'].{cidr:CidrBlock,az:AvailabilityZone,public:MapPublicIpOnLaunch}" \
  --output table

# THE decisive check: which route table has a default route
aws ec2 describe-route-tables --profile portfolio --region ap-south-1 \
  --query "RouteTables[?VpcId=='<vpc-id>'].{id:RouteTableId,routes:Routes[].DestinationCidrBlock}" \
  --output table

# The default VPC must be untouched — still 3 subnets, still its own CIDR
aws ec2 describe-vpcs --profile portfolio --region ap-south-1 \
  --query "Vpcs[?IsDefault].{id:VpcId,cidr:CidrBlock}"
```

**The third command is the one that matters.** It should show one route table with `0.0.0.0/0` and one with only `10.0.0.0/16`. If both have `0.0.0.0/0`, the private tier isn't private.
