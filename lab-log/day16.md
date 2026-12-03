# Day 16 — Terraform fundamentals, state, and the first apply/destroy cycle

**Date:** 2026-12-03 (plan session 8)
**Goal:** learn the `init → plan → apply → destroy` loop on something small and free, before session 9 builds a real VPC.
**Outcome:** six resources created, verified from the CLI, then destroyed and verified gone. **The loop works.**

---

## The mental model

Terraform compares three things:

```
   1. your configuration     main.tf
            ↕
   2. the state file         terraform.tfstate
            ↕
   3. reality                what AWS actually has
```

| Command | Reads reality? | Writes reality? | Writes state? |
|---|---|---|---|
| `init` | no (downloads the provider) | no | creates the backend |
| `fmt` | no | no | no |
| `validate` | no (syntax + references only) | no | no |
| **`plan`** | **yes — `Describe*` calls** | no | no |
| **`apply`** | yes | **yes** | **yes** |
| **`destroy`** | yes | **deletes** | **yes** |

**Why state exists:** AWS has no idea your block is called `aws_vpc.main`. **State is the translation** between your names and AWS's IDs.

```
main.tf:          resource "aws_vpc" "main"
terraform.tfstate: aws_vpc.main → vpc-02779ab250c5aaa2f
```

**Delete state and Terraform no longer knows the VPC is yours — it will try to create a second one.**

---

## HCL — blocks

```hcl
block_type "label" "optional_label" {
  argument = value
}
```

| Block | Purpose |
|---|---|
| **`terraform`** | settings for Terraform itself — versions, backend |
| **`provider`** | credentials and region for one cloud |
| **`resource`** | **something to create** |
| `variable` | input |
| `output` | value printed after apply |
| `data` | **read** something that already exists |
| `module` | call a reusable bundle |

### Version pinning

```hcl
terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}
```

| Constraint | Means |
|---|---|
| **`~> 6.0`** | **`>= 6.0, < 7.0`** — patch and minor updates, refuse major |
| `= 6.74.0` | exactly that version |
| `>= 6.0` | anything from 6 up, **including 7** — risky |

**Without a pin, `init` today and next year download different providers and your code behaves differently with no visible cause.** `init` resolved `~> 6.0` to **v6.74.0** and recorded it in `.terraform.lock.hcl` — **which is committed.**

### Provider — no keys in the file

```hcl
provider "aws" {
  region  = var.region
  profile = var.profile
}
```

**`profile` makes Terraform read `~/.aws/credentials`.** This is the whole reason the named profile matters: **credentials never enter the repo.**

### Resource — the addressing

```hcl
resource "aws_vpc" "main" { ... }
          ↑          ↑
       type      your label
```

**Together: `aws_vpc.main`** — the address used in state, in plan output, and in `terraform state list`.

### References create the dependency graph

```hcl
resource "aws_subnet" "public" {
  vpc_id = aws_vpc.main.id      # not a string — a dependency edge
}
```

> **`aws_vpc.main.id` means: "this cannot exist until that exists, and it needs the ID."**

**You never write an order.** You write references, and Terraform derives the order. **`destroy` walks the same edges backwards.**

```
aws_subnet.public              -> data.aws_availability_zones.available
aws_internet_gateway.main      -> aws_vpc.main
aws_route_table.public         -> aws_vpc.main
aws_route.default              -> aws_internet_gateway.main
aws_route.default              -> aws_route_table.public
aws_route_table_association    -> aws_route_table.public
aws_route_table_association    -> aws_subnet.public
```

### Data sources read, never create

```hcl
data "aws_availability_zones" "available" {
  state = "available"
}

# used as:
availability_zone = data.aws_availability_zones.available.names[0]
```

**A data source asks AWS a question at plan time and creates nothing.** Using it here avoids hardcoding `ap-south-1a`, which may not exist in another region.

---

## Reading plan output

### Symbols

| Symbol | Meaning | Worry? |
|---|---|---|
| **`+`** | create | expected |
| `~` | update **in place** | usually fine |
| **`-`** | destroy | ⚠️ check why |
| **`-/+`** | **destroy and recreate** | ⚠️⚠️ **the dangerous one** |

**`-/+` appears when you change an argument AWS cannot modify in place.** The plan prints `# forces replacement` on the specific argument. **Fine for a subnet; an outage for a database.**

### The summary line

```
Plan: 6 to add, 0 to change, 0 to destroy.
```

**Read all three.** A non-zero third number deserves a question before you type `yes`.

### `(known after apply)`

```
+ id         = (known after apply)    ← AWS generates it at creation
+ cidr_block = "10.0.0.0/16"          ← you supplied it
```

**Anything referencing an unknown value is also unknown** — which is why the subnet's `vpc_id` is `(known after apply)`.

### Two things the plan cannot tell you

1. **Whether your intent matches your config.** It says "I will create 10.0.0.0/16" — it cannot say "…which is the wrong CIDR." **Reading the plan is a human job.**
2. **Whether traffic will actually flow.** It knows you created a route, not that the subnet works. **That's what verification is for.**

---

## The apply

```
Plan: 6 to add, 0 to change, 0 to destroy.

aws_vpc.main: Creation complete after 2s [id=vpc-02779ab250c5aaa2f]
aws_internet_gateway.main: Creation complete after 0s [id=igw-0e0d92cbcef3106f8]
aws_route_table.public: Creation complete after 0s [id=rtb-0a6d510af2fc80cad]
aws_route.default: Creation complete after 1s [id=r-rtb-…]
aws_subnet.public: Creation complete after 11s [id=subnet-022768095d1e1c8bd]
aws_route_table_association.public: Creation complete after 0s [id=rtbassoc-…]

Apply complete! Resources: 6 added, 0 changed, 0 destroyed.
```

**What the timestamps reveal:**

```
VPC (2s)
 ├── IGW          ┐
 ├── route_table  ├── all three created IN PARALLEL (0s each)
 └── subnet       ┘   (subnet took 11s — subnets are slower)
      ↓
route (needs igw + route_table)      1s
association (needs subnet + route_table)  0s
```

**Three resources built simultaneously because none depends on the others — only on the VPC.** That parallelism is Terraform reading the graph, not a scheduler you configured.

**Subnets take ~11s; everything else is near-instant.** Real VPCs feel slow for this reason.

### Verification — never trust "Apply complete!"

```bash
aws ec2 describe-vpcs --region ap-south-1 --profile portfolio \
  --filters "Name=tag:Name,Values=terraform-minimal-vpc" \
  --query "Vpcs[].[VpcId,CidrBlock,State]" --output table
```
```
+------------------------+---------------+------------+
|  vpc-02779ab250c5aaa2f |  10.0.0.0/16  |  available |
+------------------------+---------------+------------+
```

```bash
aws ec2 describe-route-tables --region ap-south-1 --profile portfolio \
  --filters "Name=tag:Name,Values=terraform-minimal-rt-public" \
  --query "RouteTables[].Routes[].[DestinationCidrBlock,GatewayId,State]" --output table
```
```
+--------------+-------------------------+---------+
|  10.0.0.0/16 |  local                  |  active |
|  0.0.0.0/0   |  igw-0e0d92cbcef3106f8  |  active |
+--------------+-------------------------+---------+
```

**The `local` route is created automatically by AWS** for the VPC CIDR — it's what lets subnets talk to each other. **You only ever add the default route.**

**That second row is Day 13's rule, executed by code:** `0.0.0.0/0 → igw-*` = public subnet.

**And the association, checked separately:**

```
subnet-022768095d1e1c8bd | rtbassoc-0467ac59779d77efe | Main=False
```

**`Main=False` = an explicit association, not the VPC's main route table.** Exactly what a deliberate public subnet needs.

---

## State anatomy

### `terraform state list` — the mapping table

```
data.aws_availability_zones.available
aws_internet_gateway.main
aws_route.default
aws_route_table.public
aws_route_table_association.public
aws_subnet.public
aws_vpc.main
```

### What one entry holds

```
address      : aws_vpc.main
  -> AWS id  : vpc-02779ab250c5aaa2f
  -> cidr    : 10.0.0.0/16
  -> arn     : arn:aws:ec2:ap-south-1:977099009814:vpc/vpc-02779ab250c5aaa2f

attribute count in state: 25
```

**Terraform caches every attribute AWS returned — 25 for a VPC.** That's what lets `plan` detect drift and show you current values.

### File structure

```json
{
  "version": 4,                    // state format version, not Terraform's
  "terraform_version": "1.17.2",   // which binary wrote it
  "serial": 15,                    // increments on EVERY write
  "lineage": "…",                  // identity of this state file
  "resources": []
}
```

| Field | Why it matters |
|---|---|
| **`serial`** | every plan-refresh and apply bumps it. Ended at **15** across one session |
| **`lineage`** | detects "this isn't my state file" — protects against copying the wrong one |
| `terraform_version` | a newer binary can refuse an older format |

### Why state is never committed

```
arn: aws:ec2:ap-south-1:977099009814:vpc/vpc-02779ab250c5aaa2f
                       ↑ account ID, plaintext
```

**The ARN alone leaks the account.** And some resources store far worse:

| Resource | Plaintext in state |
|---|---|
| `aws_db_instance` | `password`, `master_user_secret` |
| **`aws_iam_access_key`** | **`secret` — a live credential** |
| `aws_secretsmanager_secret_version` | `secret_string` |
| `aws_ssm_parameter` (SecureString) | `value` |

> **State is a credentials file that also happens to describe infrastructure.**

### The four ways people destroy their own infrastructure

| Action | Result |
|---|---|
| Delete/overwrite `terraform.tfstate` | Terraform forgets → **creates duplicates** |
| **`terraform state rm <addr>`** | Terraform forgets **one** resource; the real thing keeps running and billing, **with nothing tracking it** |
| Hand-edit the JSON | `serial`/`lineage` mismatch → refuses to load |
| Two people `apply` the same state | last write wins; the other's resources become orphans → **remote state + locking (S10)** |

**`state rm` is the dangerous one** — it deletes nothing. **It just hides the resource from you.**

### Useful commands

```bash
terraform state list                  # addresses
terraform state show aws_vpc.main     # cached attributes
terraform show                        # whole state, readable
terraform output                      # declared outputs only
terraform output -json                # for scripts
```

---

## The destroy — and why the output is more informative than apply's

### It refreshes first

```
aws_vpc.main: Refreshing state... [id=vpc-02779ab250c5aaa2f]
aws_internet_gateway.main: Refreshing state... [id=igw-0e0d92cbcef3106f8]
...
```

**Terraform re-read all six resources from AWS before planning.** Without that, destroy would plan against a possibly stale state file.

### Order is the creation graph, reversed

```
association ─┐
route ───────┴──▶ destroyed first (nothing depends on them)
  ↓
subnet, igw, route_table ──▶ in parallel
  ↓
vpc ──▶ last
```

### Every value is known now

| Apply plan | Destroy plan |
|---|---|
| `id = (known after apply)` | `id = "vpc-02779ab250c5aaa2f" -> null` |

**Which is what makes the destroy plan a full inventory of what you built.**

### AWS creates four resources with every VPC — you declared none of them

```hcl
default_security_group_id = "sg-06b886fccf8a5f439"
default_network_acl_id    = "acl-00b0b1826c91b012b"
default_route_table_id    = "rtb-07060b3e087630408"   ← becomes the MAIN route table
dhcp_options_id           = "dopt-04c0297202c2b98b9"
```

| Hidden resource | Default behaviour |
|---|---|
| **default security group** | **inbound = itself only, outbound = all** ← closed |
| **default NACL** | **rule 100 allow all, 32767 deny all** ← wide open |
| **main route table** | inherited by every unassociated subnet |
| DHCP options | DNS settings |

**These are exactly the four things found on Day 13 by inspecting the account — now visible as their origin.** It explains "the defaults are opposites."

**Operational consequence:** you cannot delete a VPC while its default SG has an ENI attached — that is the `DependencyViolation` in the teardown checklist.

### Day 13 confirmed by the provider

```
availability_zone    = "ap-south-1a"
availability_zone_id = "aps1-az1"
```

**ZoneName is remapped per account; ZoneId is stable.** Here it is in real state.

### Verification — three counts, all zero

```bash
aws ec2 describe-vpcs      … --query "length(Vpcs)"              # → 0
aws ec2 describe-internet-gateways … --query "length(InternetGateways)"  # → 0
aws ec2 describe-subnets   … --query "length(Subnets)"            # → 0
```

**"Destroy complete! Resources: 6 destroyed." is Terraform's claim. The CLI is the proof** — and they can disagree when something was created outside Terraform.

### State after destroy

```
13 KB → 401 bytes       resources: 6 → 0
serial: 7 → 15          refresh and destroy each bump it
```

**Terraform does not delete the state file — it empties it.** `"resources": []` is the correct end state.

---

## Files created

```
terraform/minimal/
├── README.md        what it builds, how to run it, cost: zero
├── main.tf          terraform + provider + data source + 6 resources
├── variables.tf     region (with a validation guard), profile, CIDRs, name prefix
├── outputs.tf       vpc_id, subnet_id, AZ, IGW id, route table id, verify command
└── .terraform.lock.hcl   committed — pins provider v6.74.0
```

**`.tfstate` and `.terraform/` are gitignored** — verified before the first commit.

---

## Scorecard

| Block | Status |
|---|---|
| HCL blocks, provider, resources | ✅ |
| References → implicit dependency graph | ✅ |
| `init` / `fmt` / `validate` / `plan` | ✅ |
| **`apply` — 6 resources created** | ✅ |
| Verification from the AWS CLI | ✅ |
| Reading plan symbols and `(known after apply)` | ✅ |
| **State anatomy + why never committed** | ✅ |
| **`destroy` + triple verification** | ✅ |
| Variables and outputs in depth | ⏭ **deferred to S9** — matters more with 4 subnets |

---

## Errors and gotchas

| # | Issue | Lesson |
|---|---|---|
| 1 | I said "five resources"; the plan said **6** | **count what the plan says, not what you assumed** |
| 2 | `terraform version` typo'd as `teraform` earlier | PATH/typo checks first |
| 3 | Subnet took **11s** while others took 0s | subnets are genuinely slower — not a hang |
| 4 | `state rm` considered as "cleanup" | **it hides resources, it does not delete them** |

---

## Five things to drill

1. **`plan` reads reality; it is not offline.** That's why the three-way comparison works and why `plan` takes a second.
2. **References create order.** You never write a sequence — you write `aws_vpc.main.id` and the graph follows.
3. **`-/+` means destroy-and-recreate.** Read `# forces replacement` before typing `yes`.
4. **State is a credentials file.** ARNs leak the account; some resources store secrets in plaintext.
5. **`destroy` refreshes first**, walks the graph backwards, and **empties** the state rather than deleting it.

---

## Interview answers

**"What does Terraform actually do?"**
> *"It compares three things: the configuration, the state file, and reality. `plan` reads reality with Describe calls and shows the diff. `apply` changes reality and updates state. State is the mapping between my resource addresses and AWS IDs — without it Terraform would lose track and try to create duplicates. That's also why state is never committed: it holds ARNs and sometimes plaintext secrets."*

**"How does Terraform know what order to create things in?"**
> *"I don't tell it. I write references — `vpc_id = aws_vpc.main.id` — and each reference is a dependency edge. Terraform builds a graph and creates independent resources in parallel. In my lab the IGW, route table and subnet were all created simultaneously because they only depended on the VPC. Destroy walks the same graph backwards, which is why a VPC can't be deleted before its subnets."*

**"What's the riskiest thing in a Terraform plan?"**
> *"A `-/+` — destroy and recreate. It appears when you change an argument AWS can't modify in place, like a subnet CIDR or a database identifier. On a subnet it's harmless; on a database it's an outage. The plan prints `# forces replacement` on the exact argument, so you read the plan before approving, not after."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why does state need to exist at all? what surprised you about the creation order? what would you say if asked "why not just click in the console?")*
