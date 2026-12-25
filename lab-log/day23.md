# Day 23 — S10 rebuilt: the module, the move, and the state that changed house

**Date:** Wed 24 Dec 19:41 → Thu 25 Dec ~03:05 · Fri 25 Dec 18:32 → Sat 26 Dec ~03:15
**Session:** S10 repeat — extract to a module, call it twice, `moved`, S3 backend, `sensitive`, `plan -out`
**Artefact:** `terraform/modules/vpc/` + `terraform/vpc/` on branch `rebuild/terraform` — **34 resources across two environments, state in S3, every concept proved with a plan or a grep**

---

## What this session was

S9 built one VPC from a ticket. **S10 turns that flat file into something reusable** — a module with an API, called twice, with the state moved twice: first from the root's addresses into the module's, then from the local disk into a bucket.

**Two sittings, and both ran long.** **≈ 7 h 25 on the 24th** (extraction, `moved`, the backend) and **≈ 8 h 45 on the 25th** (`for_each`, tags, `sensitive`, `plan -out`) — **against a 3 h budget.** The pattern is now unmistakable and belongs in the record rather than in a resolution to do better: **every Terraform session has run 2.5–5× its estimate, and the overrun is almost entirely in the concepts, not the typing.**

---

## 1. What moved, and what had to stay

```
terraform/vpc/              root module
  main.tf                   terraform { }  +  provider "aws" { }  +  module "vpc" { }
  variables.tf              locals.common_tags
  moved.tf                  the state moves
  outputs.tf                what the caller can see

terraform/modules/vpc/      child module
  main.tf                   1 data source + 9 resource blocks
  variables.tf              vpc_cidr · az_count · name_prefix  (later: environment)
  outputs.tf                vpc_id · public_subnet_ids · private_subnet_ids
```

**Two blocks stayed in the root, and neither is a style choice:**

- **`terraform { }`** describes *this configuration's* requirements, not a reusable unit's
- **`provider "aws" { }`** — **a child module never declares a provider.** It receives one from the caller

**And that second rule explains why `default_tags` still works after extraction:** the module inherits the provider, **so all five cost keys still apply to every resource inside it with no tag code in the module at all.**

---

## 2. The bug that passes today and breaks tomorrow

During extraction the `name_prefix` substitution was done in all six `Name` tags — **and the CIDR was left as a literal:**

```hcl
resource "aws_vpc" "payments-v2" {
  cidr_block = "10.0.0.0/16"        ← var.vpc_cidr declared, validated, documented, read by nothing
}
```

**`plan` showed no change, because the literal equalled what was in state.** **No error, no warning, no `validate` complaint.**

> **A declared-but-unused value is not an error. It is silent configuration that will be wrong the second time it is called.**

**Same shape as `common_tags` being defined and referenced by nothing on the 22nd.** **Two instances of the same failure mode in one week is a pattern, not bad luck: in Terraform, an unused input is invisible until a second consumer exists.**

**Caught by reading the file, not by any command.** **Fixed to `var.vpc_cidr`, used in three places (the VPC and both subnet blocks).**

---

## 3. Nine `moved` blocks, and then one

**Extraction changes every address:**

```
before   aws_vpc.payments-v2
after    module.vpc.aws_vpc.payments-v2
```

**Without a `moved` block that reads as destroy 17 and create 17.** **So nine blocks — one per resource, not one per instance:**

```hcl
moved {
  from = aws_vpc.payments-v2
  to   = module.vpc.aws_vpc.payments-v2
}
```

**The counted resources move as a single block each, three instances inside.**

### `plan` promised; `apply` performed

**After the nine blocks, the plan said:**

```
Plan: 0 to add, 0 to change, 0 to destroy.
```

**And `terraform state list` still showed the OLD addresses:**

```
aws_vpc.payments-v2
aws_subnet.payments-v2-public[0]
…
```

**That is correct behaviour and looked like a bug.** **`moved` is enacted by `apply`, never by `plan`.** **The plan previews the re-addressing; state is rewritten only when the apply runs — and the apply reports `0 added, 0 changed, 0 destroyed` because nothing was created or destroyed.**

**After the apply:**

```
module.vpc.aws_vpc.payments-v2
module.vpc.aws_subnet.payments-v2-public[0]
…
```

> **The sentence for an interview:** *"`plan` promised the move, `apply` performed it, and the counts were zero because the only thing that changed was the address."*

### Then `for_each` made all nine obsolete

**Adding `for_each` changes the module's address again:**

```
module.vpc                     →   module.vpc["dev"]   and   module.vpc["prod"]
```

**Every `to = module.vpc.aws_vpc.payments-v2` now names an address that no longer exists** — **and Terraform validates that a `moved` destination exists in the configuration, so nine blocks became nine errors.**

**All nine were deleted and replaced with one:**

```hcl
moved {
  from = module.vpc
  to   = module.vpc["dev"]
}
```

**One module address to one instance address, carrying seventeen resources.** **The addresses underneath are relative, so the module move is a single statement — which is the real argument for moving at the module level whenever you can.**

---

## 4. The state migration, and the near-miss

**Backend block, inside `terraform { }` — the only place a backend may live:**

```hcl
backend "s3" {
  bucket         = "portfolio-tfstate-977099009814"
  key            = "rebuild/terraform.tfstate"
  region         = "ap-south-1"
  encrypt        = true
  dynamodb_table = "portfolio-tfstate-lock"
  profile        = "portfolio"
}
```

**`key` is `rebuild/…`, never `vpc/…`** — **a second working tree must never share a state key with the one on `master`.**

**And `profile` is not redundant:** **the backend is initialised before the provider exists, so it does not inherit the provider's credentials.** **Without it, init authenticates as `default` — whose keys are dead.**

### What actually happened

**`terraform init` refused, correctly:**

```
Error: Backend initialization required, please run "terraform init"
Reason: Backend configuration changed
```

**Then `-migrate-state` configured the backend and — did not copy the state.** **The evidence:**

```
S3      s3://…/rebuild/          (nothing)
local   terraform.tfstate         0 bytes
local   terraform.tfstate.backup  32,078 bytes     ← the 17 resources, here
plan                              17 to add        ← a second VPC proposed
```

**`-migrate-state` asks one question — *"Do you want to copy existing state to the new backend?"* — and the answer that copies is `yes`.** **Anything else configures the backend and copies nothing.** **Terraform then moves the real state aside to `.backup` and creates an empty local file.**

### The recovery

```cmd
terraform state push terraform.tfstate.backup
```

**A manual version of what the flag was supposed to do.** **Then three proofs, all of them required:**

```
S3 object        rebuild/terraform.tfstate   32,077 B
state entries    18, read over the new backend
plan             0 to add, 0 to change, 0 to destroy
```

> **Any two of those three is not a migration.** **A plan reading `0/0/0` against an empty backend and an empty config would also say zero — the object in the bucket is what proves it landed.**

### And the deprecation

```
Warning: Deprecated Parameter
The parameter "dynamodb_table" is deprecated. Use parameter "use_lockfile" instead.
```

**Terraform 1.17 prefers S3-native locking — a conditional-write lockfile in the same bucket — over a DynamoDB table.** **Both work; the table is deprecated, not removed.** **The honest interview answer is not "use the modern one" but "here is what each is for, and why a lock table cannot be managed by the configuration it locks".**

**That circularity is why `bootstrap/` exists and why its state is local:** **the table cannot live in the bucket it protects, and it cannot be locked by itself.** **Same for the bucket — created by CLI in S7, adopted by `state-bucket/` with `import`.**

---

## 5. `for_each`, and the tag that `default_tags` cannot carry

```hcl
module "vpc" {
  source   = "../modules/vpc"
  for_each = {
    dev  = { vpc_cidr = "10.0.0.0/16", az_count = 3, name_prefix = "payments-v2" }
    prod = { vpc_cidr = "10.8.0.0/16", az_count = 3, name_prefix = "payments-v2-prod" }
  }

  vpc_cidr    = each.value.vpc_cidr
  az_count    = each.value.az_count
  name_prefix = each.value.name_prefix
  environment = each.key
}
```

**`each.key` is the map key; `each.value` is the entry.** **`environment = each.key` needs no extra field, because the key already is the name.**

**Predict before running: `17 to add`, not 34.** **Dev's seventeen are re-addressed by `moved`; only prod's are new.** **Got 17.**

### The problem the second environment exposes

**`default_tags` is provider-level, and there is one provider.** **So every resource in this state — dev **and** prod — would inherit `Environment = "dev"`.** **Cost allocation grouped by environment would bill prod's network as dev's.**

**Three ways out, and they are different designs, not different syntaxes:**

| | how | verdict |
|---|---|---|
| **A — the module takes `environment`** | fourth module variable; six tag blocks become `merge({ Name = … }, { Environment = var.environment })`; **the resource tag wins over `default_tags`** | **chosen** |
| **B — a root directory per environment** | `envs/dev/` and `envs/prod/`, separate states, separate providers | **the real-world pattern** |
| **C — accept it** | note the lie | rejected |

**A was chosen to learn the mechanism. B is what production does, and the reason is not preference:**

**① Different accounts.** Production usually lives in a separate AWS account. **Different account ⇒ different credentials ⇒ different provider ⇒ different state.** **`for_each` over environments becomes impossible, not merely inadvisable.**

**② Blast radius.** One state means one `plan`, one `apply`, one lock, one `destroy`. **A bad interpolation in dev appears in prod's review. One `terraform destroy` can take both.**

**Plus:** permissions (prod applies under a role developers can't assume), change control (a separate pipeline and approval gate), state size and lock contention, and the ability for environments to diverge on purpose.

**`for_each` over environments is right for identical, short-lived, non-production stacks** — per-PR previews, per-tenant sandboxes. **Saying "I used `for_each` over environments" without that caveat sounds like you'd do it to production.**

### The result, from AWS

```
10.0.0.0/16   dev    vpc-payments-v2
10.8.0.0/16   prod   vpc-payments-v2-prod
```

**One module, two CIDRs, two `Environment` tags — and `Project`, `ManagedBy`, `CostCentre`, `Owner`, `Ticket` still arriving from the provider with no tag code in the module.**

---

## 6. `sensitive` — and what it does not do

```hcl
variable "demo_secret" {
  type      = string
  sensitive = true
  default   = "hunter2-not-a-real-secret"
}
```

**`plan` and `apply` both render `(sensitive value)` / `<sensitive>`.** **Then:**

```cmd
aws s3 cp s3://portfolio-tfstate-977099009814/rebuild/terraform.tfstate - --profile portfolio | findstr hunter2
```

```
"value": "hunter2-not-a-real-secret",
```

> **`sensitive` suppresses display. It does not encrypt storage.** **The value sits in an S3 object in plaintext, readable by anything holding `s3:GetObject` on the bucket.**

**And the second leak, found while inspecting the saved plan:**

```cmd
terraform show -json tfplan
→ {"sensitive": true, "value": "hunter2-not-a-real-secret"}
```

**`-json` hands the value straight back.** **Plan artefacts are attached to CI jobs, uploaded as build outputs and pasted into tickets — so a saved plan is as sensitive as the state.**

**Therefore:** state encrypted and access-controlled · `tfplan` gitignored and never uploaded · real secrets in Secrets Manager, never in a variable that merely *claims* to be sensitive.

---

## 7. `plan -out` — the gap between reviewed and applied

```cmd
terraform plan -out=tfplan
terraform show tfplan
```

**`show` renders the binary plan as text, so the thing you reviewed is the thing you apply.**

**Then the test that makes the point:**

```
config      demo_secret default = "changed-after-the-plan-was-saved"
tfplan      value = "hunter2-not-a-real-secret"        ← frozen at plan time

terraform apply tfplan
→ no confirmation prompt · 0 added, 0 changed, 0 destroyed
→ output = "hunter2-not-a-real-secret"                  ← the edited-away value
```

**The configuration was not consulted.** **A saved plan is a decision already taken; `apply tfplan` executes it.**

**Then `terraform plan` showed `~ demo_secret = "changed-after-the-plan-was-saved"`** — **state and config disagreeing, because the apply honoured a plan from before the edit.**

> **Review at 10:00, apply at 17:00, and you have applied the 10:00 decision.** **That is the whole argument for short-lived plans and for applying the plan you just reviewed, in the same job.**

---

## 8. Numbers

```
resources          34   (17 per environment, from one module)
state entries      36   (18 per module instance, including the data source)
dev               10.0.0.0/16   vpc-00a651a10693d0837
prod              10.8.0.0/16   vpc-0e4c761b104cb703f
plan at for_each   17 to add, 0 to change, 0 to destroy
state object       32,077 B at 02:17, key rebuild/terraform.tfstate
terraform          v1.17.2 · aws provider 6.75.0 (locked, ~> 6.0)
moved blocks       9 (resource-level) → then 1 (module-level)
elapsed            ≈ 7 h 25 + ≈ 8 h 45 ≈ 16 h, against a 3 h budget
```

---

## 9. What went wrong

| # | symptom | cause | cost |
|---|---|---|---|
| 1 | `An attribute name is required after a dot` | placeholder `???` pasted into `outputs.tf` | 5 min |
| 2 | module plan showed no change while `var.vpc_cidr` was unused | literal CIDR — **silent, no error** | found by reading |
| 3 | nine `moved` blocks invalid after `for_each` | destination addresses no longer exist | 10 min |
| 4 | `state list` still old after a `0/0/0` plan | **`moved` is enacted by apply, not plan** | 5 min, and a lesson |
| 5 | `-migrate-state` left state in `.backup`, S3 empty | the copy prompt was not answered `yes` | **20 min + a 17-resource near-miss** |
| 6 | `plan` → `17 to add` on a live stack | consequence of #5 — would have duplicated the VPC | caught before apply |
| 7 | `InvalidAccessKeyId` / `AuthFailure` | no `AWS_PROFILE` in a fresh `cmd` window | 2 min, twice |
| 8 | `git status short` reported a clean tree | missing `--`; git read `short` as a path | 2 min |
| 9 | `dynamodb_table` deprecation warning | Terraform 1.17 prefers `use_lockfile` | recorded, not changed |

**Eight of the nine were caught by a command whose output was read carefully. The ninth — the unused `vpc_cidr` — was caught by reading the file, and it was the only one that would have produced wrong infrastructure rather than an error.**

---

## 10. Interview answers this earns

> *"I extracted a hand-written VPC into a module with three inputs and three outputs, then moved the existing 17 resources into it using `moved` blocks — nine of them, one per resource — and verified with `plan` showing 0 to add, 0 to change, 0 to destroy. Worth noting: that plan didn't change state. `moved` is enacted by `apply`, so the addresses were still on the old paths until I applied. The apply reported 0/0/0 and rewrote all seventeen addresses, which is exactly what the counts should say when the only change is a rename.*
>
> *I then called the same module twice with `for_each` for dev and prod, which replaced those nine blocks with a single module-level move. The plan said 17 to add rather than 34, which is how you know the move worked.*
>
> *That exposed a real limit: `default_tags` is provider-level, so it can't carry a per-environment value. I moved `Environment` out of the provider defaults and into the module as a variable merged per resource, and left the five genuinely-constant keys in `default_tags`. The alternative — and what production actually does — is a root directory per environment with its own state and its own provider, because prod usually lives in a different AWS account, and one state can't hold two identities.*
>
> *On state: I migrated the state from local to S3. `-migrate-state` configured the backend but didn't copy the state, leaving the resources in the local `.backup` file and an empty bucket that would have planned seventeen new resources. I recovered with `state push` from the backup and verified three things instead of one — the object in the bucket, the state entries read over the new backend, and a zero plan. The lesson I'd give anyone doing this: after a migration, check the destination, not just the plan.*
>
> *And two on secrets: `sensitive = true` redacts the plan and the apply log, but the value is in the state file in plaintext — I proved it by grepping it out of S3. `terraform show -json` on a saved plan also returns it in clear. So state and plan artefacts are treated as sensitive material, and real secrets go in Secrets Manager.*"

---

## 11. What I learned (in my own words)

*(fill in — 3–5 sentences: what does `moved` actually change, and why did the plan say zero? Why did `-migrate-state` leave your state behind, and what would you check first next time? And why is one state per environment the production answer rather than one state with `for_each`?)*
