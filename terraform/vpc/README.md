# `terraform/vpc/` — two isolated VPCs, one module, called twice

Brownfield ticket: the account already has a **default VPC** (`172.31.0.0/16`) holding live workloads. This configuration adds **separate, isolated** VPCs for a new `payments` service and never references the default one.

**26 resources** — 13 per environment. No NAT Gateway. **Nothing here costs money.**

```
terraform/vpc/            the root — backend, provider, two module calls
└── modules/vpc/          the network itself — 13 resources per call
```

---

## Address plan

Two environments, deliberately different ranges so they can never overlap each other or the default VPC:

| | dev | prod |
|---|---|---|
| VPC | `10.6.0.0/16` | `10.8.0.0/16` |
| public-1 (AZ-a) | `10.6.0.0/24` | `10.8.0.0/24` |
| public-2 (AZ-b) | `10.6.1.0/24` | `10.8.1.0/24` |
| private-1 (AZ-a) | `10.6.2.0/24` | `10.8.2.0/24` |
| private-2 (AZ-b) | `10.6.3.0/24` | `10.8.3.0/24` |

Subnets are derived with `cidrsubnet(var.vpc_cidr, 8, N)` — `/16` plus 8 bits = `/24`. **Indices 0–1 are public, 2–3 private**, so the two tiers can never be handed the same block. **251 usable addresses per subnet** (AWS reserves 5: network, VPC router, DNS, future, broadcast).

**Why these ranges:** overlapping CIDRs can never be peered, so a range collision today is a permanent constraint tomorrow. `modules/vpc/variables.tf` **rejects anything starting `172.31.`** at plan time — a validation block, not a comment.

---

## Routing — the part that makes a tier public or private

```
public route table    0.0.0.0/0 → igw    ← this single route makes it public
private route table   (no routes)        ← this absence makes it private
```

Both route tables always contain the implicit `local` route AWS adds for the VPC CIDR.

**`map_public_ip_on_launch`** is not set here — a public IP with no IGW route is still unreachable. **The route table decides, nothing else.**

### Deliberately absent: NAT

With no NAT Gateway and no `0.0.0.0/0` route, the private tier cannot reach the internet. That satisfies *"not internet-reachable"*, but it has a cost that surfaces in **S13**:

> An ECS task in the private tier cannot pull its image from ECR, write logs to CloudWatch, or read from S3.

The fix is **VPC endpoints** (`ecr.api`, `ecr.dkr`, `s3` gateway, `logs`) or a NAT Gateway at roughly **$33/month per AZ**. That decision belongs to the deployment session — **this configuration only builds the network.**

---

## Security groups are NOT here

They were, and they were **removed on review** in December 2026.

| | |
|---|---|
| what was wrong | `sg-alb` and `sg-task` plus five rules were created here, attached to nothing — there is no ALB and no ECS service in this configuration |
| why it matters | **a security group attached to nothing enforces nothing.** It was the statement of a policy, not the policy |
| where they went | **S13**, created alongside the ALB and the service **and attached in the same apply** |
| what left with them | `var.app_port` — the port the ALB reaches the tasks on is a property of the deployment, not of the network |

**The module now carries no `alb`, `task` or `app_port` vocabulary.** A network module should not know its consumer's nouns.

---

## Files

| File | Contents |
|---|---|
| `vpc/main.tf` | `terraform{}` with the **S3 backend + DynamoDB lock**, provider, `aws_caller_identity`, `locals.common_tags`, and **two module calls** (`vpc_dev`, `vpc_prod`) |
| `vpc/variables.tf` | `region` |
| `vpc/outputs.tf` | grouped **`dev`** and **`prod` objects** — `vpc_id`, `vpc_cidr`, `public_subnet_ids`, `private_subnet_ids` |
| `modules/vpc/main.tf` | AZ data source, VPC, 4 subnets, IGW, 2 route tables, 1 route, 4 associations |
| `modules/vpc/variables.tf` | `vpc_cidr`, `name_prefix`, `environment`, `az_count` — with the `172.31.` validation |
| `modules/vpc/outputs.tf` | 4 outputs — the IDs the next layer consumes |
| `.terraform.lock.hcl` | committed — pins the provider version and checksums |

**State is remote**, not local: S3 `vpc/terraform.tfstate` with DynamoDB locking. The backend carries its own `profile = "portfolio"` — the S3 backend does **not** inherit `provider "aws"` credentials.

---

## How to verify it after applying

```bash
# 1. Both VPCs exist, and neither touches the default VPC's range
aws ec2 describe-vpcs --profile portfolio --region ap-south-1 \
  --query "Vpcs[?CidrBlock=='10.6.0.0/16'||CidrBlock=='10.8.0.0/16'].{id:VpcId,cidr:CidrBlock,default:IsDefault}"

# 2. Four subnets per environment, matching the cidrsubnet arithmetic
aws ec2 describe-subnets --profile portfolio --region ap-south-1 \
  --query "Subnets[?VpcId=='<vpc-id>'].{cidr:CidrBlock,az:AvailabilityZone}" --output table

# 3. THE decisive check — exactly one route table with a default route, per VPC
aws ec2 describe-route-tables --profile portfolio --region ap-south-1 \
  --query "RouteTables[?VpcId=='<vpc-id>'].{id:RouteTableId,routes:Routes[].DestinationCidrBlock}" \
  --output table

# 4. The default VPC is untouched — still 3 subnets, still 172.31.0.0/16
aws ec2 describe-subnets --profile portfolio --region ap-south-1 \
  --query "Subnets[?VpcId=='<default-vpc-id>'].CidrBlock"
```

**The third command is the one that matters.** It should show one route table with `0.0.0.0/0` and one with only the local route. **If both have `0.0.0.0/0`, the private tier isn't private** — and no security group can save it.

---

## What this deliberately does not build

```
security groups      → S13, attached to the ALB and the service
ALB / target group   → S13
ECS cluster / tasks  → S13
NAT / VPC endpoints  → S13's cost decision (endpoints, not a $33/month NAT)
```

**The module knows about address space, zones, routes and tags. Nothing about the application.**
