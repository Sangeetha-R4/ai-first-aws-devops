# Day 22 — S9 rebuilt from the ticket, with no answer key

**Date:** Tue 22 – Thu 24 Dec 2026
**Session:** S9 repeat — the VPC built again from the ticket alone, on a branch with the answer key deleted
**Artefact:** `terraform/vpc/` on branch `rebuild/terraform` — 17 resources built, verified from the CLI, destroyed, teardown proved

---

## What this session was

The first VPC (S9, October) exists on `master` as 109 + 24 + 27 lines of finished code. **Reading finished Terraform is not the same skill as writing it**, and that gap is what this session was for.

So the answer key was removed rather than hidden:

```
branch              rebuild/terraform, cut from d2f851a
files deleted       7 — vpc/{main,variables,outputs,README}.tf, modules/vpc/{main,variables,outputs}.tf
commit              92f4542  "rebuild: clear the VPC root and module for a from-scratch S9/S10 repeat"
```

**`master` still holds all seven.** The branch gives a real `git diff` against the key — which a gitignored `practice/` directory would not.

**Allowed during the rebuild:** the ticket, and the AWS provider docs. Not the answer key.

**Three deliberate differences from the original**, so that a memorised constant would break loudly rather than quietly pass:

| | original S9 | this rebuild |
|---|---|---|
| name | `payments` | `payments-v2` |
| CIDR | `10.6.0.0/16` | **`10.0.0.0/16`** |
| AZs | 2 | **3** |
| security groups | present, attached to nothing | **absent — they belong to S13** |

Two evenings, 13 h 36 m of wall clock in total. The number matters later.

---

## Evening one — and a directory that refused to work

`terraform init -reconfigure` succeeded. Then every single command failed with the same error:

```
Error: Backend initialization required, please run "terraform init"

Reason: Unsetting the previously set backend "s3"
```

**Cause:** `.terraform/terraform.tfstate` — not the state file, the *metadata* file — still recorded `backend "s3"` from the configuration that had been deleted. The config no longer declared a backend, so Terraform saw a contradiction: *"this directory uses S3"* versus *"no backend block"*.

**What did not fix it:**

```
terraform init -reconfigure   →  "Terraform has been successfully initialized!"
                                 backend type: s3        ← unchanged
```

**`-reconfigure` reports success and leaves the record alone** when the config no longer declares a backend at all.

**What did:** deleting that one file and re-initialising.

```cmd
del .terraform\terraform.tfstate
terraform init
```

**What was not touched:** the S3 bucket, `vpc/terraform.tfstate` inside it, anything in AWS. **The file held directions to the state, not the state.**

> **Rule:** a Terraform working directory is three things — config, state, and metadata about where the state lives. Changing the backend under a working directory leaves the third stale, and the first error you get will blame the backend, not the metadata.

---

## The header — three rejected versions

### Version 1 — `provider` nested inside `terraform`

```
Error: Unsupported block type

  on main.tf line 9:
   9:   provider "aws" {
Blocks of type "provider" are not expected here.
```

**Inside `terraform { }` the only legal blocks are `required_version`, `required_providers`, `backend`, `cloud`, `provider_meta`.** Everything else is a sibling at column 0.

### Version 2 — `project = "portfolio"`

**`project` is Google Cloud vocabulary.** The AWS provider has no such argument. The correct argument is `profile`, and it is a *name* — an entry in `~/.aws/credentials`, never a key. **No credential enters the `.tf` file.**

Verified in the provider docs: `profile` appears in the Argument Reference; `project` appears zero times.

**Precedence, which is why `profile` must be stated at all:**

```
1  provider configuration          ← where this block sits
2  environment variables
3  shared credentials file
4  shared config file
5  container credentials
6  instance profile
```

**Omitting `profile` falls to the `default` entry, whose keys are dead — `InvalidClientTokenId`.**

### Version 3 — three opens, two closes

```
Error: Unclosed configuration block
```

**Closing braces must line up under their opener.** That is not style advice; it is how you count them.

---

## "No changes" — the plan that proved nothing

Header-only config, plan:

```
No changes. Your infrastructure matches the configuration.
```

**True and worthless: zero resources were declared, so Terraform never contacted AWS.** **It compared nothing with nothing.**

> **Rule:** a plan is only evidence when the resource count is non-zero. `0 to add` on an empty config is arithmetic, not verification.

---

## Evening two — variables, tags, subnets

### The variable file

```hcl
variable "vpc_cidr" {
  type        = string
  default     = "10.0.0.0/16"
  description = "..."

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && !startswith(var.vpc_cidr, "172.31.")
    error_message = "Enter a valid cidrhost and should not start with 172.31"
  }
}

variable "az_count" {
  type    = number
  default = 3
}

locals {
  common_tags = {
    Project     = "portfolio"
    Environment = "dev"
    ManagedBy   = "terraform"
    CostCentre  = "Finance"
    Owner       = "Sang"
    Ticket      = "NET-4127"
  }
}
```

**`variable` vs `locals` — the test that decides it:**

> **"Would someone hand me a different value for this at run time?"**
> Yes → `variable`. No, it's a fact or derived → `locals`.

**And the asymmetry that forces it:** **a variable cannot reference a resource.** An input may not depend on the thing being built. **A local can.**

**The default, decided deliberately:** silence means `10.0.0.0/16`. **The alternative was no default plus a committed `terraform.tfvars`.** Both work unattended — proven:

```
terraform plan -input=false            →  Error: No value for required variable
TF_VAR_vpc_cidr=10.0.0.0/16 plan       →  works
```

**Nobody present does not mean it hangs; it means it stops before creating anything.** **A default converts "someone forgot" into "we built the network we guessed"** — acceptable here because it is a solo rebuild, not acceptable where a wrong CIDR is permanent.

### The validation that lied three times

**Round 1** — `can()` wrapped the whole comparison:

```hcl
condition = can((cidrhost(count.index, var.az_count)) && !startswith("172.31."))
```

**`terraform validate` said `Success!`** — and **that was the first lie: `validate` does not run `validation` blocks.** Only `console`, `plan` and `apply` evaluate them.

`console` then rejected a perfectly good value:

```
Error: Invalid value for variable
  on variables.tf line 1:   variable "vpc_cidr" {
    │ var.az_count is 3
    │ var.vpc_cidr is "10.0.0.0/16"
Enter a valid cidrhost and should not start with 172.31
```

**Why a good value failed:** `startswith` with one argument is an *error*; `can()` wraps the whole `&&`; the expression errored; so `can()` returned `false`; so the condition said "bad value" **about the one value that was fine.**

> **`can()` is a silencer.** Wrap it around the single call that legitimately fails on bad input — never around the comparison — or a typo in the expression becomes a rejection of valid data, with the error message blaming the data.

**Round 2** — the variable's name was quoted:

```hcl
!startswith("var.vpc_cidr", "172.31.")
```

**Quoted = nine characters of text. Unquoted = a reference.** So the guard asked *"does the literal string `var.vpc_cidr` start with `172.31.`?"* — always false — so `!false` was always true, **and the guard protected nothing while reading exactly like a guard.**

**Round 3 — both halves verified, in both directions:**

```
terraform plan -var "vpc_cidr=172.31.0.0/16"   →  rejected   ← the exclusion half
terraform plan -var "vpc_cidr=not-a-cidr"      →  rejected   ← the parsing half
terraform plan                                  →  10.0.0.0/16 accepted
```

### `default_tags` — the map written once

```hcl
provider "aws" {
  region  = "ap-south-1"
  profile = "portfolio"

  default_tags {
    tags = local.common_tags
  }
}
```

**Before wiring it, the plan said `No changes` — and that was the third false green.** `common_tags` was *defined and read by nobody*. **Terraform does not warn about unused locals or unused variables.** No error, no hint, no `validate` complaint.

> **Rule:** an unused value is valid configuration that does nothing. **The only thing that exposed it was a change I predicted and did not get.**

**After wiring it, the plan said `0 to add, 1 to change`, and the diff showed the mechanism:**

```
    tags      = { "Name" = "vpc-payments-v2" }          ← written on the resource
  ~ tags_all  = {
      + "CostCentre"  = "Finance"                        ← from ONE map
      + "Environment" = "dev"
      + "ManagedBy"   = "terraform"
      + "Owner"       = "Sang"
      + "Project"     = "portfolio"
      + "Ticket"      = "NET-4127"
        # (1 unchanged element hidden)                   ← Name
    }
```

**`tags` unchanged, `tags_all` grown.** **That asymmetry is the signature of `default_tags`.** **If `tags` grows too, the resource was tagged by hand and the "once" is gone.**

---

## `count.index` — five bugs, one concept

| # | written | why wrong |
|---|---|---|
| 1 | `availability_zone = count.index` | a **number** where a **string** is required |
| 2 | `availability_zone = data.…available[count.index]` | indexed the **object**, not its `names` attribute |
| 3 | `availability_zone = …available[names[i]]` | `names` is an attribute (dot), and `i` is not defined |
| 4 | `cidr_block = "10.0.1.0/24"` | a literal with `count = 3` → **three identical CIDRs** |
| 5 | `subnet_id = aws_subnet.x.id[count.index]` | bracketed the **attribute**; must bracket the **resource** |

**The correct forms:**

```hcl
availability_zone = data.aws_availability_zones.available.names[count.index]
cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index)                    # public
subnet_id         = aws_subnet.payments-v2-public[count.index].id
```

**Read an address left to right:**

```
aws_subnet.payments-v2-private   →  a collection of 3 instances
[count.index]                    →  pick one
.id                              →  read that instance's id
```

**`count` is not a number — it is an object with exactly one field.** Asking for the number gives:

```
Error: Invalid "count" attribute
The "count" object does not have an attribute named "".
The only supported attribute is count.index
```

**And the offset belongs to the address arithmetic, never to the instance selector:**

```hcl
cidr_block = cidrsubnet(var.vpc_cidr, 8, count.index + var.az_count)   # netnum 3,4,5  ✔
subnet_id  = aws_subnet.payments-v2-private[count.index].id            # instance 0,1,2 ✔
```

**Writing `[count.index + var.az_count]` asks for instance 3, 4, 5 — and there are three.** **Worse: `terraform validate` passed that version**, because an index is only out of range once the value is known. **Fourth false green of the session, from the same command.**

**Two different numbers, two different jobs:**

| | question | values |
|---|---|---|
| `availability_zone` index | **where physically** | **0, 1, 2 — no offset** |
| `cidr_block` netnum | **which address block** | **0–2 public, 3–5 private** |

**Offsetting the AZ would have put private subnets in different zones from their public pairs, and `names[3]` does not exist.** **The pairing is the design:** one public and one private subnet per AZ, so an ALB in a zone can reach the private subnet in the same zone.

---

## The route that must not exist

```hcl
resource "aws_route" "payments-v2-private-route" {   ← written, then deleted
  route_table_id = aws_route_table.payments-v2-private-rt.id
}
```

```
Error: Invalid combination of arguments
"destination_cidr_block": one of destination_cidr_block, destination_ipv6_cidr_block,
destination_prefix_list_id must be specified
```

**A route is a pair — destination and target.** There is no such thing as an empty route. **And that is the design, not an obstacle:**

> **The private tier is private because the resource does not exist.** Not a blackhole route. Not a route to nowhere. **Absence.**

**Proved after the apply:**

```
public table     10.0.0.0/16 → local
                 0.0.0.0/0   → igw-0756bc442d7260c38   active

private table    10.0.0.0/16 → local                    ← the only row
```

**And `0.0.0.0` is not `0.0.0.0/0`:**

```
Error: "0.0.0.0" is not a valid CIDR block: invalid CIDR address: 0.0.0.0
```

**An address is not a range. `/0` is what makes it "everything".**

**Also worth recording: inline `route` blocks and a standalone `aws_route` may not be used on the same table** — *"Doing so will cause a conflict of rule settings and will overwrite rules."* **And the argument name changes between them: `cidr_block` inline, `destination_cidr_block` standalone.**

---

## 17 resources

```
aws_vpc.payments-v2                                    vpc-027cc87fe83988f72     10.0.0.0/16
aws_subnet.payments-v2-public[0..2]                    6 subnets, /24, 3 AZs
aws_subnet.payments-v2-private[0..2]
aws_internet_gateway.payments-v2-igw                   igw-0756bc442d7260c38
aws_route_table.payments-v2-public-rt                  rtb-01e083729cee33c15
aws_route_table.payments-v2-private-rt                 rtb-000d4f436e92f8ea7
aws_route.payments-v2-public-route                     0.0.0.0/0 → igw
aws_route_table_association.payments-v2-public[0..2]
aws_route_table_association.payments-v2-private[0..2]
```

**The number is derived, never typed:**

```
aws_vpc              1
subnets              2n     where n = az_count = 3
IGW                  1
route tables         2
aws_route            1      (public only)
associations         2n
                     ──
                     6 + 2n + 4  = 6 + 6 + 4 = 16  ... plus the VPC = 17
```

**Predicted 17 before the first block was written. Got 17.**

---

## Six checks — from the API, not from the apply output

**① VPC**

```
10.0.0.0/16   isDefault=False   state=available
```

**② Six subnets, paired per zone**

```
10.0.0.0/24  ap-south-1a  payments-v2-public-subnet0
10.0.1.0/24  ap-south-1b  payments-v2-public-subnet1
10.0.2.0/24  ap-south-1c  payments-v2-public-subnet2
10.0.3.0/24  ap-south-1a  payments-v2-private-subnet0
10.0.4.0/24  ap-south-1b  payments-v2-private-subnet1
10.0.5.0/24  ap-south-1c  payments-v2-private-subnet2
```

**③/④ Routes** — as above: public has `0.0.0.0/0 → igw`, private has `local` only.

**⑤ Associations** — three public subnets on the public table, three private on the private table. **The VPC's main route table had zero subnets attached.** **A subnet is associated with the main table at birth; the six associations are what move them.**

**⑥ Tags** — `tag:GetResources` was denied (`AccessDenied: not authorized to perform tag:GetResources`), so the check ran per resource type with `tag:` filters:

```
describe-vpcs              → 1
describe-subnets           → 6
describe-internet-gateways → 1
describe-route-tables      → 2
                             ──
                             10
```

---

## Two things the tags cannot cover

**① The VPC's main route table is untagged.**

```
taggable resources found: 11
carry all six keys:       10
  MISSING -> rt rtb-0e8cfaa38176f0593   keys=NONE
```

**That table is `rtb-0e8cfaa38176f0593` — created by AWS with the VPC, never by Terraform.** **`default_tags` applies to what the provider creates.** **Same for the default security group and default NACL.** **"Every resource tagged" can only mean every resource Terraform created** — unless the defaults are adopted with `aws_default_route_table` / `aws_default_security_group` and tagged explicitly.

**② Only 11 of the 17 resources are taggable at all.**

```
aws_route                     no tags API
aws_route_table_association   no tags API
```

**So "17 resources, all tagged" is not expressible.** **The honest claim:**

> **10 of 10 taggable resources carry all six cost-allocation keys, applied from one map by the provider.**

**That sentence survives the follow-up question. "Everything's tagged" does not.**

---

## `describe-tags` gave a different answer — and it was wrong

```
aws ec2 describe-tags --filters "Name=key,Values=Ticket" "Name=value,Values=NET-4127" \
    "Name=resource-type,Values=subnet" --query "length(Tags)" --output text
→ 8

aws ec2 describe-subnets --filters "Name=tag:Ticket,Values=NET-4127" \
    --query "length(Subnets)" --output text
→ 6
```

**Two of the eight IDs do not exist:**

```
InvalidSubnetID.NotFound: The subnet ID 'subnet-0e44c5b56ab79c9fe' does not exist
```

> **`describe-tags` serves stale tag entries for resources that are gone. `describe-<type>` with a `tag:` filter reads the resources themselves.**

**Consequence if trusted:** the destroy verification would have shown two surviving subnets that were never there — **and the next hour would have been spent chasing ghosts in an account that was already clean.**

**Also recorded from the same evening:** `%R%` in a fresh `cmd` window is a literal string (`Provided region_name '%R%'`), and a missing `AWS_PROFILE` produces `AuthFailure` because it silently falls back to the dead `default` profile.

| error | meaning |
|---|---|
| `AuthFailure` / `InvalidClientTokenId` | **wrong profile** |
| `AccessDenied` | right identity, **missing permission** |
| `InvalidSubnetID.NotFound` | right identity, **resource is gone** |

**`aws sts get-caller-identity` separates the first from the other two, and belongs at the start of any session.**

---

## Destroy, and four proofs

```
Destroy complete! Resources: 17 destroyed.
```

**Order, which is the reverse of creation and the only order that works:**

```
associations ×6 → route → 2 route tables → IGW → subnets ×6 → VPC
```

**A VPC cannot be deleted while anything still lives inside it.**

```
subnets in the destroyed VPC    0
VPCs left in the account        vpc-0409bd0af26230be4   172.31.0.0/16   True
tagged Ticket=NET-4127          vpcs 0 · subnets 0 · igw 0 · route-tables 0
resources in local state        0
```

**One VPC in the account, and it is the default one, untouched since before the first session.**

---

## Numbers

```
elapsed            13 h 36 m       Tue 22 Dec 17:51 → 23:26   (5 h 35)
                                   Wed 23 Dec 17:24 → Thu 24 Dec 01:25   (8 h 01)
resources built    17  (predicted 17)
taggable           11  of 17      10 carry all six keys
subnets            6   /24         10.0.0.0/24 … 10.0.5.0/24
terraform          v1.17.2         required_version = "v1.17.2" as written
aws provider       6.75.0          locked; constraint ~> 6.0
answer-key files   7   deleted on the branch, intact on master
false greens       4              validate ×3, plan-with-zero-resources ×1
```

---

## What went wrong

| # | symptom | cause | cost |
|---|---|---|---|
| 1 | every command: *Backend initialization required* | stale `.terraform/terraform.tfstate` recording `s3` | **~50 min** |
| 2 | *Unsupported block type* | `provider` nested inside `terraform` | 10 min |
| 3 | *Unclosed configuration block* | 3 opens, 2 closes | 5 min |
| 4 | `project` rejected | GCP argument in an AWS provider | 15 min |
| 5 | plan `No changes`, read as success | 0 resources ⇒ AWS never called | 5 min |
| 6 | *Invalid value for variable* on a valid CIDR | `can()` around the whole comparison | 20 min |
| 7 | guard silently dead | `"var.vpc_cidr"` quoted | 10 min |
| 8 | tags existed, nothing changed | `locals` read by nobody | 10 min |
| 9 | `count.index` as an AZ string | number vs string | 5 min |
| 10 | three subnets, one CIDR | literal instead of `cidrsubnet` | 5 min |
| 11 | *Invalid "count" attribute* | `count` treated as a number | 5 min |
| 12 | *Missing resource instance key* ×2 | bracket after the attribute | 10 min |
| 13 | `0.0.0.0` rejected | address, not a range | 2 min |
| 14 | *Invalid combination of arguments* | an `aws_route` with no destination | 5 min |

**Roughly 2 h 40 m of the 13 h 36 m was spent on errors, and every one was reported by Terraform or the AWS CLI before anything was created.** **Only one reached AWS at all — and it was rejected at plan time, not at apply.**

---

## Interview answers this earns

> *"I rebuilt a VPC from a ticket rather than from an existing config, on a branch where the original implementation had been deleted so I couldn't copy it. Seventeen resources — a VPC, six subnets across three AZs, an internet gateway, two route tables, one route and six associations — written from the provider docs. I predicted 17 before writing the first block, and got 17.*
>
> *The design decision worth explaining is the private tier: it has no route to the internet, and I expressed that by not declaring a route at all rather than by declaring a blackhole. I proved it from the API — the private table has exactly one row, the local route AWS creates for me, and the public table has the `0.0.0.0/0 → igw` row that makes it public. A subnet isn't public because of a label; it's public because of what its route table can reach.*
>
> *Tagging: I wrote the cost-allocation map once in a `locals` block and applied it through the provider's `default_tags`, so seventeen resources inherit six keys without a single `tags` argument. Then I checked what that claim actually covers — ten of the ten taggable resources carry all six keys, but seven resources have no tags API at all, and the VPC's main route table was created by AWS rather than by me, so it's untagged. I'd rather say that precisely than say 'everything is tagged'.*
>
> *The mistake I'd flag: `terraform validate` passed three separate configurations that were broken — it doesn't evaluate variable validation blocks, and it doesn't evaluate index expressions. Green `validate` means 'it parses'. I learned to test with `plan`, and to test a validation rule in both directions — a good value must pass and a forbidden value must fail — because I had a guard that read perfectly and protected nothing."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: what did it cost you to write this VPC yourself versus reading the finished one? which of the four false greens would have hurt you most in a real pipeline? and what would you now say to someone who tells you "the plan was green, so it's fine"?)*
