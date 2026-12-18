# Day 21 — the Terraform remainder, and a design correction

**Date:** Thu 17 – Fri 18 Dec 2026
**Session:** not a plan session — the deferred Terraform block (files only)
**Artefact:** `modules/vpc/` reduced to a pure network module · security groups handed to S13

---

## What this block was meant to be

The plan said: finish the file walkthrough — Chunk 4, both `outputs.tf`, `bootstrap/`, `state-bucket/` — 354 lines, ~1h35.

**What happened:** Chunk 4 was walked, then **removed from the module entirely.** The rest of the files did not get taught. Net movement: **725 → 602 lines**, and the module lost seven resources it should never have had.

---

## Chunk 4 — two security groups and five rules, then gone

TODO 7 and TODO 8 added `aws_security_group.alb`, `aws_security_group.task` and five `aws_vpc_security_group_*_rule` resources to `modules/vpc/main.tf`.

Two questions were asked of them, and both were correct.

### "in this vpc are we using task sg? coz if its for fargate we dont have one here"

Verified: **nothing attached either group.** Not the module, not the root, not any other config. `grep -rn "aws_security_group"` outside the module returned **only the two output definitions**.

```
resources created by this chunk     7
consumers of those resources        0
```

**Seven declarations, no tenants.**

### "why is this even here when it does not serve a purpose though it is free"

**This is the objection that decided it.** Free is not a reason to keep something.

### The defence, and why it failed

| I argued | It failed because |
|---|---|
| "the ticket named an ALB and tasks" | the ticket named the **tenants**, not a requirement to build their guard rails before they exist |
| "the pairing needs one parent that sees both" | **S13 is such a parent** — both groups can be created there and reference each other perfectly. The VPC module was never the only home; I put them there and argued backwards |
| "S13 is already 4h, this keeps it smaller" | it moved work out of the session that **owns** the work, which is not the same as reducing it |
| "six of the outputs exist to be checked" | the S9 verification used `aws ec2 describe-*`, **never `terraform output`** — zero mentions. Also post-hoc |

### The rule that came out of it

> **A security group attached to nothing enforces nothing. It is the *statement* of a policy, not the policy.**

And the test that would have caught it earlier:

> **Can this session be explained without the next one?** If a line needs session M to evaluate, the material is wrong — not the reader.

`var.app_port` went with them. The port the ALB reaches the tasks on is a **deployment** property, not a network property.

---

## The move

| Resource | Was | Now |
|---|---|---|
| `aws_security_group.alb` | `modules/vpc` | **S13** |
| `aws_security_group.task` | `modules/vpc` | **S13** |
| 2 × ingress (443, 80) | `modules/vpc` | **S13** |
| egress alb→task · ingress task←alb · egress task all | `modules/vpc` | **S13** |
| `var.app_port` | `modules/vpc/variables.tf` | **S13** |

The module now says so in its last lines, so the decision is readable without S13:

```hcl
# Security groups are NOT created here.
# ... They were built here first, in S9, and removed on review:
# a security group attached to nothing enforces nothing, and a
# network module should not carry its consumer's vocabulary.
```

**Consequence for S13:** +92 lines on an already-4-hour session. That is the honest price of putting the work where the work belongs. S13 creates the groups **and attaches them in the same apply**, so they are never unattached.

---

## Pruning — six outputs that nothing consumed

Checked both code and log, not just code:

| Output | used by code | read in `day17.md` | |
|---|---|---|---|
| `vpc_id` | 4 | — | kept |
| `vpc_cidr` | 2 | 3 | kept — the overlap proof |
| `public_subnet_ids` | 2 | — | kept |
| `private_subnet_ids` | 2 | — | kept |
| `azs_used` | 0 | 0 | **deleted** |
| `public_subnet_cidrs` | 0 | 0 | **deleted** |
| `private_subnet_cidrs` | 0 | 0 | **deleted** |
| `internet_gateway_id` | 0 | 0 | **deleted** |
| `public_route_table_id` | 0 | 0 | **deleted** |
| `private_route_table_id` | 0 | 0 | **deleted** |

**The module was 10 outputs for a caller that used 4.** Outputs are read-only views of state that still exists — deleting one loses no data, so there was nothing to protect.

## Stale state files

```
terraform/vpc/terraform.tfstate          0 resources, serial 43   deleted
terraform/vpc/terraform.tfstate.backup                           deleted
terraform/minimal/terraform.tfstate      0 resources, serial 15   deleted
terraform/minimal/terraform.tfstate.backup                       deleted
terraform/bootstrap/terraform.tfstate    1 resource              KEPT
```

**`vpc/` uses an S3 backend, so its local state was inert** — a leftover from the last destroy. **`bootstrap/`'s is the only copy of the lock table** and cannot move: the state bucket cannot hold its own creation.

**None of it was tracked by git** — `.gitignore` covers `*.tfstate`, `*.tfstate.*` and `.terraform/`. `minimal/`'s **code** was kept as the S8 record.

---

## Verified

```
terraform validate   Success! The configuration is valid.
terraform plan       Plan: 26 to add, 0 to change, 0 to destroy.
```

**26 = 13 per environment**, down from 20 — exactly seven removed, twice. The plan reaching remote state over S3 proves the whole chain is still connected after the deletion.

| | Before | After |
|---|---|---|
| `modules/vpc/main.tf` | 273 | **194** |
| `modules/vpc/variables.tf` | 59 | **53** |
| `modules/vpc/outputs.tf` | 57 | **22** |
| `vpc/outputs.tf` | 30 | **27** |
| **total** | **725** | **602** |

---

## What this block did NOT do

```
bootstrap/main.tf       taught?  no  — 81 lines, the chicken-and-egg file
state-bucket/main.tf    taught?  no  — 92 lines, import + prevent_destroy
7 concepts              taught?  no  — for_each · lifecycle · depends_on
                                      moved · plan -out · sensitive · default_tags
rebuild                 done?    no  — deferred to the ladder
```

**These are owed, not cancelled.** The rebuild now starts at the bottom of a ladder rather than at the top — `minimal/` (6 resources) first, then `bootstrap/`, then the module, then the root, then `state-bucket/`.

---

## Interview answer this earns

> *"I built the ALB and task security groups in the network module, ahead of the load balancer and the service that would attach to them — because the ticket required the groups to reference each other. A review caught it: a security group attached to nothing enforces nothing. I'd argued that it was free and that the pairing needed one parent, but S13 could be that parent, so the argument didn't hold. I moved all seven resources and the `app_port` variable into the deployment session, reduced the network module to a pure network module, and verified the change with `plan` — 26 resources instead of 26 before, and 13 per environment instead of 20. I also pruned six outputs that nothing consumed, including two I had claimed existed to be checked when nothing checked them."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why is "it's free" not a reason to build something? what is the difference between a security group existing and a security group enforcing? and what did it cost you, as the person reading the file, when it contained vocabulary from a session you hadn't done?)*
