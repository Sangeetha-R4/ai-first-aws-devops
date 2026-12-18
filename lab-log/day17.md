# Day 17 — S9: An isolated VPC, built from a ticket

**Date:** Mon 7 – Tue 8 Dec 2026
**Session:** S9 (brownfield ticket) — plan session 9 of 37
**Account:** `977099009814` · **Region:** `ap-south-1` · **Provider:** AWS `~> 6.0` (locked `6.74.0`)

> **Amended 2026-12-18 — superseded in part.** The two security groups and their five rules (7 of the 20 resources below) were **moved to S13**, where they are attached to the ALB and the service at creation. Reason: a security group attached to nothing enforces nothing. Full entry in `day21.md`. **The numbers below are what was applied on the day and are left as recorded** — this log is not rewritten, only annotated.

---

## The ticket

> The **default VPC** holds live workloads in `172.31.0.0/16`. Add an **isolated** VPC for a new `payments` service.
>
> - Must **not overlap** the default VPC, and must **not disturb** it
> - **Two AZs**
> - **Public tier** — holds an ALB
> - **Private tier** — tasks here must **not be internet-reachable**
> - **Security groups reference each other, not CIDRs** (security-review requirement)
> - **Everything tagged** for cost allocation
>
> Deliverable: Terraform in `terraform/vpc/`. Show the plan before applying. Verify from the CLI afterwards. Then destroy it and prove the teardown.

This is a **brownfield** ticket: the environment already exists and holds production traffic. The failure mode being tested is not "can you write a VPC" — it is **"can you add one without breaking the one that's already running."**

---

## Result

```
Plan:    20 to add, 0 to change, 0 to destroy
Apply:   20 added, 0 changed, 0 destroyed
Verify:  all checks passed from the CLI
Destroy: 20 destroyed, verified at zero on four separate counts
Cost:    £0.00 — nothing in this configuration is billable
```

---

## Design decisions

### 1. CIDR: `10.0.0.0/16`

| Constraint | Check |
|---|---|
| RFC 1918 private | ✅ `10.0.0.0/8` |
| No overlap with default VPC `172.31.0.0/16` | ✅ verified `aws ec2 describe-vpcs` — only one VPC existed |
| Sized for growth | ✅ 65,536 addresses; AWS's own default VPC size |

**Why this is the one irreversible decision:** AWS refuses to peer VPCs with overlapping CIDRs. A collision today is a permanent constraint on the architecture, not something a later refactor fixes. `variables.tf` enforces it:

```hcl
condition = can(cidrhost(var.vpc_cidr, 0)) && !startswith(var.vpc_cidr, "172.31.")
```

### 2. Subnet layout — 2 tiers × 2 AZs = 4 subnets

| Subnet | CIDR | AZ | Public IPs |
|---|---|---|---|
| public[0] | `10.0.0.0/24` | ap-south-1a | **true** |
| public[1] | `10.0.1.0/24` | ap-south-1b | **true** |
| private[0] | `10.0.2.0/24` | ap-south-1a | false |
| private[1] | `10.0.3.0/24` | ap-south-1b | false |

Derived, never typed:

```hcl
cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index)                  # public  → indices 0,1
cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index + var.az_count)   # private → indices 2,3
```

**`cidrsubnet(prefix, newbits, netnum)`:** `newbits = 8` takes `/16 + 8 = /24`. `netnum` selects which `/24`. The offset `+ var.az_count` is what guarantees the two tiers can never be handed the same block — a mistake that would only surface at apply time, after three subnets had already succeeded.

**`/24` chosen because:** 251 usable after AWS's five reservations, 256 of them fit inside a `/16`, and it reads clearly in a plan or a diagram.

### 3. Private tier: no route out

The private route table contains **only the implicit `local` route**. There is no `0.0.0.0/0` entry and no NAT Gateway.

That is the entire mechanism. `map_public_ip_on_launch = false` is corroboration, not cause.

**The cost of this decision, which surfaces in S13:** an ECS task in this tier cannot reach ECR, S3 or CloudWatch over the internet. The fix is VPC endpoints (`ecr.api`, `ecr.dkr`, `s3` gateway, `logs`) or a NAT Gateway at roughly **$33/month per AZ**. That decision belongs to the deployment session.

### 4. Security groups by reference

```
internet ──443/80──► [sg-alb] ──8080──► [sg-task]
```

The task group's only inbound rule names the **ALB security group**, not a CIDR. Proven from the CLI:

```json
{
  "proto": "tcp", "from": 8080, "to": 8080,
  "cidrs": [],
  "sourceSG": [ "sg-0d5189194b6a89c7f" ]
}
```

### Why these groups exist before anything is attached to them

Neither group is attached to anything in this session — there is no ALB and no ECS service yet; both arrive in S13. They are built here because the ticket makes **the reference between them** a security-review requirement, and a reference needs one parent that owns both ends.

| | |
|---|---|
| this session delivers | the **tenancy policy** — who may reach the public tier, who may reach the private tier |
| S13 delivers | the **tenants** — the ALB and the service that get attached |
| why not defer the groups to S13 | the pairing is network topology, not workload detail — and S13 is already the longest session on the plan |

The cost of the split is that a reader sees a group named `task` with no tasks anywhere. The rule that keeps it honest: **a group with 443 and 80 open to `0.0.0.0/0` is harmless while attached to nothing, and becomes a finding the moment it is attached to something in a public subnet.** Nothing may be attached to `sg-alb` except the ALB.

**Why this matters:** a CIDR rule naming `10.0.2.0/24` would permit *every* host in the private tier, and would break silently if the subnet were re-addressed. The reference permits exactly one group and survives any re-addressing.

Rules are separate `aws_vpc_security_group_ingress_rule` / `_egress_rule` resources — inline `ingress {}` blocks are deprecated in provider v6 and cannot be managed individually.

### 5. Tagging

One `local.common_tags` map merged into all 20 resources:

```hcl
tags = merge(local.common_tags, { Name = "...", Tier = "..." })
```

`Project`, `Env`, `Managed`, `Service`, `CostCenter`, `Ticket` on everything — the cost-allocation requirement, enforced structurally rather than by discipline.

---

## Creation order — what the dependency graph produced

| Resource | Time | Why |
|---|---|---|
| `aws_vpc` | 2s | everything depends on it |
| `aws_internet_gateway` | 1s | references VPC only |
| `aws_subnet.private[0]` `[1]` | 1s | reference VPC only |
| `aws_route_table.public` / `.private` | 1s | reference VPC only |
| `aws_security_group.alb` / `.task` | 2s | references VPC only |
| all 5 SG rules | 0s | reference the SGs |
| `aws_route.public_default` | 0s | references the route table **and** the IGW |
| 4 × `aws_route_table_association` | 0s | references subnet **and** route table |
| **`aws_subnet.public[0]`** | **11s** | ← outlier |
| **`aws_subnet.public[1]`** | **15s** | ← outlier |

**Everything that only referenced the VPC was created in parallel.** The route, associations and rules all waited for their second dependency.

**The public subnets took 11–15s while the private ones took 1s** — the only asymmetry in the run. `map_public_ip_on_launch = true` requires AWS to configure the subnet's auto-assign-public-IPv4 attribute, which is a heavier operation than the plain subnet create. **It is visible in timing but invisible in the plan.**

Destroy walked the same graph backwards: rules → SGs → associations → route → subnets/IGW/route tables → VPC. Every resource tore down in 0–1s.

---

## Verification from the CLI (not from the apply output)

**1. The VPC exists, is not default, has DNS enabled**

```
cidr: 10.0.0.0/16   default: False
enableDnsHostnames: True   enableDnsSupport: True
```

**2. Four subnets, correct CIDR / AZ / public flag**

```
|      az      |     cidr      | publicIP  |  tier    |
|  ap-south-1b |  10.0.3.0/24  |  False    |  private |
|  ap-south-1b |  10.0.1.0/24  |  True     |  public  |
|  ap-south-1a |  10.0.0.0/24  |  True     |  public  |
|  ap-south-1a |  10.0.2.0/24  |  False    |  private |
```

**3. Route tables — the decisive check**

```
rtb-0ee2f8f518010ae83   dests: 10.0.0.0/16              targets: local
rtb-001527b4d5d0bb7c6   dests: 10.0.0.0/16, 0.0.0.0/0   targets: local, igw-06e94bdcc47753402
rtb-06283379f534c0834   dests: 10.0.0.0/16              targets: local
```

**Three route tables, not two.** The third — `rtb-0ee2f8f518010ae83` — is the **main route table AWS creates with every VPC**, and it is tagged `None` because this configuration never touched it. All four subnets have explicit associations, so the main table is unused.

**That is a safe default**: a subnet created later *without* an explicit association inherits it, and it has no internet route — so it lands private, not public.

**4. Security groups**

```
task SG inbound:  cidrs: []   sourceSG: [sg-0d5189194b6a89c7f]
both SGs after destroy: 0
```

**5. The default VPC was never touched**

```
default VPC: 172.31.0.0/16  vpc-0409bd0af26230be4
subnets:     3   (unchanged, before and after)
```

---

## Teardown proof — four separate counts

Trusting `Destroy complete!` is not proof. Four independent checks:

| Check | Result |
|---|---|
| `describe-vpcs --vpc-ids vpc-0b68fda204c368405` | `InvalidVpcID.NotFound` — **the VPC does not exist** |
| `length(Vpcs)` in ap-south-1 | **1** (the default only) |
| `length(Subnets)` in ap-south-1 | **3** (the default's only) |
| Both security groups by ID | **0** returned |
| `terraform.tfstate` | **655 bytes, 0 managed resources** |
| default VPC subnets | **3** — still intact |

---

## Resource inventory (all destroyed)

| Resource | ID |
|---|---|
| VPC | `vpc-0b68fda204c368405` |
| Internet gateway | `igw-06e94bdcc47753402` |
| public[0] `10.0.0.0/24` 1a | `subnet-00696b17f97f4443f` |
| public[1] `10.0.1.0/24` 1b | `subnet-075b449aec7343f95` |
| private[0] `10.0.2.0/24` 1a | `subnet-0dc60195f2c317c45` |
| private[1] `10.0.3.0/24` 1b | `subnet-0002e1c0820cef11e` |
| public route table | `rtb-001527b4d5d0bb7c6` |
| private route table | `rtb-06283379f534c0834` |
| main route table (AWS-created, untouched) | `rtb-0ee2f8f518010ae83` |
| default route | `r-rtb-001527b4d5d0bb7c61080289494` |
| associations | `rtbassoc-05782f8b167150697` · `rtbassoc-01848d45e84858fbf` · `rtbassoc-07c76a6c8c53e765e` · `rtbassoc-0784c60dd1bb96398` |
| SG alb | `sg-0d5189194b6a89c7f` |
| SG task | `sg-024c1677f62ed8c41` |
| rules | `sgr-08c7833c906b8fca3` · `sgr-0fde28a7d79aa0a73` · `sgr-087de9d1a9ee5c741` · `sgr-08f9eb6a5802fa947` · `sgr-0665f43d5676d0885` |

---

## Interview answers this session earns

**"Walk me through your VPC."**
> *"A /16 chosen to be clear of the existing default VPC, because overlapping CIDRs can never be peered — that's the one decision I can't undo. Four /24 subnets, two tiers across two AZs, derived with cidrsubnet from one variable so they can't overlap each other. Public tier has a route table with a default route to the internet gateway; private tier has no default route at all, so it's unreachable regardless of any security group. Security groups reference each other rather than CIDRs — the task group's only inbound rule names the ALB group, so re-addressing the subnet can't break it and no other host in that range can reach the tasks."*

**"How do you know it worked?"**
> *"Not from the apply output. I queried the route tables and confirmed exactly one has 0.0.0.0/0 pointing at the IGW — two with a default route would mean the private tier isn't private. I checked the task security group returned an empty CIDR list and a single source group. And I confirmed the default VPC still had its three subnets, because the ticket's real risk was disturbing something already running."*

**"What would you do differently?"**
> *"The private tier can't reach ECR or CloudWatch, which I know because there's no NAT and no endpoints. That's fine for a network-only session but it blocks the deployment, so endpoints are the next decision. And I'd want the state in S3 with a lock before a second person touched this — local state is fine for one engineer and unsafe for two."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why is the route table the only thing that decides public/private? what surprised you about the creation order? what would you say if asked "why not just click it in the console?" — and what does having the ticket rather than a lesson change about how you worked?)*
