# Day 13 — VPC / Networking Deep (read-only + design)

**Date:** 2026-11-25 → 2026-11-26 (plan session 5)
**Goal:** Close the biggest interview gap — VPC networking.
**Mode:** Read-only. No Terraform yet, no write permissions (both arrive in session 8/9).

---

## Block A — CIDR basics

**The formula:** `addresses = 2^(32 − prefix)`

| Prefix | Free bits | Addresses | AWS usable (−5) |
|---|---|---|---|
| /16 | 16 | 65,536 | 65,531 |
| /20 | 12 | 4,096 | 4,091 |
| /24 | 8 | **256** | **251** |
| /26 | 6 | 64 | 59 |
| /28 | 4 | 16 | 11 |

**AWS reserves 5 per subnet:** network address, VPC router, DNS resolver, future use, broadcast.

**The increment rule:**

| Addresses per subnet | Increment in | By how much |
|---|---|---|
| ≥ 512 | third octet | addresses ÷ 256 |
| 256 | third octet | 1 |
| ≤ 128 | fourth octet | addresses |

**Why /20 steps the third octet by 16:** 20 fixed bits = 8 + 8 + **4**. The prefix stops 4 bits into the third octet, so the free bits there are the rightmost 4 (values 8/4/2/1 = max 15). So the third octet can only vary by 0–15 from its fixed base — hence steps of 16.

**My real subnets:**

```
172.31.0.0/20   → 172.31.0.0   – 172.31.15.255   (ap-south-1b)
172.31.16.0/20  → 172.31.16.0  – 172.31.31.255   (ap-south-1c)
172.31.32.0/20  → 172.31.32.0  – 172.31.47.255   (ap-south-1a)
```

No overlap — consecutive /20 blocks inside `172.31.0.0/16`.

**Honest note: I skipped the CIDR calculation exercises.** Three attempts at the bit math didn't land, and I judged the effort better spent elsewhere. The six facts above plus `ipcalc` cover every real need.

```bash
apt install -y ipcalc
ipcalc 172.31.16.0/20    # shows network, broadcast, host range, usable count
```

**Decision: no more manual subnet arithmetic.** Terraform calculates it, AWS validates it, `ipcalc` answers any question in one command. **Understanding the shape matters; computing the bits does not.**

---

## Block B — Reading the real VPC

### The rule

> **A subnet is public or private based on ONE thing only: its route table.**
> Not the name, not the CIDR, not the security groups.

```
subnet → route table association → 0.0.0.0/0 → IGW ?  yes = public, no = private
```

### My actual config

```
SUBNETS
subnet-01e7d017da42f45d0  172.31.32.0/20  ap-south-1a  MapPublicIp=True
subnet-041c0ad7394519fd1  172.31.0.0/20   ap-south-1b  MapPublicIp=True
subnet-0a655b690b17577bb  172.31.16.0/20  ap-south-1c  MapPublicIp=True

ROUTE TABLES
rtb-0ba5c3e3a03d20c6e    Main = True    explicit associations = NONE
  Routes:
    172.31.0.0/16  → local
    0.0.0.0/0      → igw-0dec6fdbb0b59341f

INTERNET GATEWAY
igw-0dec6fdbb0b59341f  attached to vpc-0409bd0af26230be4
```

### The insight most people miss

**`Associations: []` does not mean "unused".** It means this is the VPC's **main route table**, which is **implicitly associated with every subnet that has no explicit association of its own**.

```
VPC vpc-0409bd0af26230be4
 └── main route table: 0.0.0.0/0 → IGW
       ├── subnet-01e7d017da42f45d0 (1a) → inherits → PUBLIC
       ├── subnet-041c0ad7394519fd1 (1b) → inherits → PUBLIC
       └── subnet-0a655b690b17577bb (1c) → inherits → PUBLIC
```

**All three subnets are public.** The VPC has exactly **one route table and zero private subnets**. `MapPublicIpOnLaunch=True` on all three confirms it.

**The interview answer:**

> *"You can't tell a public subnet from its CIDR. You check its route table. If `0.0.0.0/0` points at an internet gateway it's public; if it points at a NAT gateway or there's no default route it's private. And if the subnet has no explicit association, it inherits the VPC's main route table."*

### How to check any VPC

```bash
# Which route table does this subnet actually use?
aws ec2 describe-route-tables --filters "Name=association.subnet-id,Values=subnet-XXXX" --query 'RouteTables[].Routes'

# If empty, it uses the main route table:
aws ec2 describe-route-tables --filters "Name=vpc-id,Values=vpc-XXXX" --query 'RouteTables[?Associations[0].Main==`true`].Routes'
```

### What makes a subnet private — the minimum

| Step | Cost |
|---|---|
| Create a **new route table** (no `0.0.0.0/0 → igw`) | **free** |
| **Explicitly associate** it with the subnet | **free** |

**That's it.** NAT is **not** required — NAT is only for outbound internet access.

| Goal | What you need |
|---|---|
| Private, no internet at all | route table + association (**free**) |
| Private, outbound only | + **NAT Gateway** (~$33/mo per AZ) |
| Private, AWS services only | + **VPC endpoints** |

---

## Block C — IGW vs NAT vs VPC endpoint

| | **Internet Gateway** | **NAT Gateway** | **VPC Endpoint** |
|---|---|---|---|
| Direction | both ways | **outbound only** | to AWS services only |
| Reachable from internet | ✅ | ❌ | ❌ |
| Purpose | public subnets | private needing internet | private needing AWS services |
| Cost | **free** | ~$0.045/h + per GB | interface ~$0.01/h; **S3/DynamoDB gateway = free** |
| Scope | one per VPC | **one per AZ** | per service per AZ |

### The decision tree

```
Reachable FROM the internet?
  YES → IGW in route table      → public subnet
  NO  → needs to reach OUT?
          AWS services only?    → VPC endpoint (cheapest)
          anywhere?             → NAT Gateway
          nothing?              → no default route (isolated)
```

### Two details worth knowing

**1. NAT is AZ-scoped.** One in `1a` cannot serve `1b`. A resilient private setup needs **one NAT per AZ** → 3 AZs ≈ **$99/month** before data charges. **That's why NAT is the expensive option.**

**2. Gateway vs interface endpoints:**

| Type | Services | Cost | Route table change |
|---|---|---|---|
| **Gateway** | **S3, DynamoDB** only | **free** | yes — a route entry |
| **Interface** | everything else (ECR, SSM, Secrets Manager…) | ~$0.01/h per AZ | no — DNS-based |

### The ECR trap — three endpoints, not two

| Endpoint | Type | Free? | Purpose |
|---|---|---|---|
| `ecr.api` | interface | ~$0.01/h | registry API calls |
| `ecr.dkr` | interface | ~$0.01/h | the actual image pull |
| **`s3`** | **gateway** | **FREE** | **image layers** |

**Image layers are stored in S3.** With only the two ECR endpoints, auth succeeds and the pull starts, then **fails fetching layers**. This is the classic mistake.

**Cost comparison for the app tier (2 AZs):**

| Option | Monthly |
|---|---|
| NAT (1 per AZ for HA) | **~$66** + $0.045/GB |
| VPC endpoints (4 interface-AZs @ $0.01/h) | **~$29** + $0.01/GB |
| s3 gateway | **$0** |

**Endpoints are roughly half the cost** — and the better security posture (no internet path at all).

**Honest nuance:** endpoints only work if the app needs *nothing but AWS services*. If it also calls external APIs or needs OS patching, **NAT is needed anyway** and endpoints become optional. My app pulls from ECR and writes to CloudWatch only → **endpoints**.

---

## Block D — Route 53

**Global service.** Structure: hosted zone → records.

### Public vs private hosted zone

| | **Public** | **Private** |
|---|---|---|
| Resolves from | the internet | **inside a VPC only** |
| Example | `www.mysite.com` → ALB | `db.internal` → RDS |
| Requires | a registered domain | **a VPC association** |

**Internal service discovery without public DNS = private hosted zone associated with the VPC.**

### Alias vs CNAME

| | **CNAME** | **Alias** |
|---|---|---|
| Points to | another DNS name | an **AWS resource** |
| **Zone apex** | ❌ **illegal** | ✅ **works** |
| Charged per query | ✅ yes | ❌ **no** |

**Why CNAME can't work at the apex:** the apex must hold `NS` and `SOA` records, and a CNAME must be the **only** record for a name. Those cannot coexist. **Alias resolves as an A record, so it does.**

**Practical consequence:** `mysite.com` (no `www`) → ALB **requires an Alias record**.

### Health checks

Route 53 probes an endpoint and removes it from DNS when unhealthy — this is what makes **failover** routing work. The `/health` endpoint built for ECS in session 13 is the same endpoint Route 53 would probe.

### Routing policies (recap, CP Domain 3)

Simple · Weighted (% split) · Latency (measured speed) · **Failover (health check)** · Geolocation (country) · Geoproximity (distance + bias) · Multivalue.

---

## Block E — Bastion vs Session Manager

### Bastion (old way)

```
You ──SSH:22──▶ Bastion (public subnet, public IP, port 22 open)
                    └──SSH:22──▶ Private instance
```

Requires: extra EC2 instance (~$8/mo) · public IP · **port 22 open** · SSH key stored on the bastion · SG chaining · another server to patch.

### Session Manager (modern way)

```
You ──AWS API──▶ SSM ──agent──▶ Private instance
                  (no inbound port at all)
```

| | **Bastion** | **Session Manager** |
|---|---|---|
| Public IP | ✅ needed | ❌ none |
| Open inbound port | ✅ 22 | ❌ **none** |
| SSH keys | ✅ manage | ❌ none |
| Extra instance | ✅ | ❌ none |
| **Session recording** | partial | ✅ **full → S3/CloudWatch** |
| Access control | SSH keys on a server | **IAM policy** |
| Cost | ~$8/mo + public IP | **free** |

**What Session Manager gives you that a bastion fundamentally cannot:** **IAM-controlled access with a full audit trail per session.** Revoke someone's shell access by changing a policy — not by hunting for their key on a server.

### Requirements — and the trap

1. **SSM agent** running (pre-installed on Amazon Linux 2+ and Ubuntu AMIs)
2. **IAM role** with `AmazonSSMManagedInstanceCore`
3. **A network path to SSM** — one of:

| Path | Mechanism | Cost |
|---|---|---|
| **A. Via NAT** | outbound 443 to `ssm.ap-south-1.amazonaws.com` | ~$33/mo |
| **B. Via VPC endpoints** | interface endpoints for **`ssm`**, **`ssmmessages`**, **`ec2messages`** | ~$0.01/h each |

**I initially said "NAT is required" — wrong.** Neither is required; you need **one of the two**. A fully isolated instance with the three endpoints works with no NAT.

**Same trap as ECR:** people add the obvious endpoint and miss the supporting ones. **Session Manager needs three.**

```bash
aws ssm start-session --target i-0123456789abcdef0 --profile portfolio
```

No `ssh`, no key, no port — and it's audited.

---

## Block F — Design exercise (3-tier VPC)

### 1. Subnet CIDR table

VPC `10.0.0.0/16`, /24 subnets, third octet increments by 1, gaps left for growth.

| Tier | AZ | CIDR | Range | Public? | Why |
|---|---|---|---|---|---|
| Public | ap-south-1a | **10.0.1.0/24** | .1.0 – .1.255 | ✅ | `0.0.0.0/0 → IGW` |
| Public | ap-south-1b | **10.0.2.0/24** | .2.0 – .2.255 | ✅ | same |
| App | ap-south-1a | **10.0.11.0/24** | .11.0 – .11.255 | ❌ | no default route; endpoints are DNS-based |
| App | ap-south-1b | **10.0.12.0/24** | .12.0 – .12.255 | ❌ | same |
| Data | ap-south-1a | **10.0.21.0/24** | .21.0 – .21.255 | ❌ | `local` route only |
| Data | ap-south-1b | **10.0.22.0/24** | .22.0 – .22.255 | ❌ | same |

**Gaps (1–2, 11–12, 21–22)** leave room to add subnets later without renumbering.
Each /24 = 256 − 5 = **251 usable**.

### 2. Route tables — three

**A route table is a list of destinations. A gateway is a destination you point at.** Different objects.

| Route table | Subnets | Routes |
|---|---|---|
| **Public** | 10.0.1.0/24, 10.0.2.0/24 | `10.0.0.0/16 → local`<br>`0.0.0.0/0 → igw-xxx` |
| **App** | 10.0.11.0/24, 10.0.12.0/24 | `10.0.0.0/16 → local`<br>**no default route** (endpoints resolve via DNS) |
| **Data** | 10.0.21.0/24, 10.0.22.0/24 | `10.0.0.0/16 → local` **only** |

**With NAT instead of endpoints,** the App table would have `0.0.0.0/0 → nat-xxx`.

**Data has only `local`** — that is what makes it isolated. No route out, ever.

### 3. Security group chain

**Security groups have allow rules only.** ("Both allow and deny" is the NACL.)

| SG | Inbound | Source |
|---|---|---|
| **ALB SG** | TCP **443** | `0.0.0.0/0` |
| **Task SG** | TCP **8080** | **`sg-alb`** (SG reference) |
| **RDS SG** | TCP **5432** | **`sg-task`** (SG reference) |

```
Internet ──443──▶ [ALB SG] ──8080──▶ [Task SG] ──5432──▶ [RDS SG] ──▶ PostgreSQL
```

**Nothing else is allowed in.** Only the ALB accepts traffic from `0.0.0.0/0`.

**Why SG references beat CIDRs:** a CIDR breaks when you add a subnet or AZ, and grants access to *anyone* who launches in that range. An SG reference follows the resource and is self-documenting.

### 4. App-tier outbound decision — **VPC endpoints**

| Option | Monthly (2 AZs) |
|---|---|
| NAT Gateway ×2 | ~$66 + $0.045/GB |
| `ecr.api` + `ecr.dkr` (4 interface-AZs) | ~$29 + $0.01/GB |
| **`s3` gateway** | **$0** |

**Chosen: endpoints** — half the cost, no internet path at all, and the app only talks to ECR and CloudWatch.

**Caveat:** if the app needed external APIs or OS patching, NAT would be required anyway.

---

## Scorecard

| Block | Result |
|---|---|
| A — CIDR | **facts understood, arithmetic exercises skipped by decision** |
| B — read the real VPC | ✅ main route table insight grasped |
| C — IGW/NAT/endpoint | ✅ decision tree + cost comparison |
| D — Route 53 | ✅ alias-vs-CNAME reasoning was the strongest answer of the session |
| E — bastion vs Session Manager | ✅ but said "NAT is required" (it's one of two paths) |
| F — design exercise | ✅ after the CIDR table was supplied |

## Errors and corrections

| # | I said | Correct |
|---|---|---|
| 1 | "NAT Gateway is required for Session Manager" | **One of two paths** — NAT *or* 3 endpoints (`ssm`, `ssmmessages`, `ec2messages`) |
| 2 | "internet gateway, nat gateway, **storage gateway**" for route tables | **Storage Gateway is hybrid storage**, not a VPC component. Route tables ≠ gateways |
| 3 | "both allow and deny" for SG chain | **SGs are allow-only.** Deny is NACL |
| 4 | ECR needs `ecr.api` + `ecr.dkr` | **Plus the `s3` gateway endpoint** — image layers live in S3 |

## Five things to drill

1. **Public vs private = the route table.** No association → inherits the **main** route table.
2. **A subnet becomes private with a route table + association — free.** NAT is only for outbound.
3. **Private ECS → ECR needs 3 endpoints**, and the **s3 gateway is free but mandatory**.
4. **Alias at the apex, never CNAME** — NS/SOA conflict. Alias queries are free.
5. **Session Manager > bastion** — no port, no keys, IAM-controlled, recorded. Needs `ssm` + `ssmmessages` + `ec2messages` if there's no NAT.

## CLI note

**Repeated mistake: `\` line continuation in cmd.exe.** cmd uses `^` or nothing. Three failing attempts before switching to single-line commands. **Rule: in cmd, always one line.**

---

## What I learned (in my own words)

*(fill in — 3-5 sentences: why does the main route table matter more than the subnet's CIDR? why are VPC endpoints cheaper than NAT for a private ECS task? what would you say if asked "how do you reach an instance with no public IP"?)*
