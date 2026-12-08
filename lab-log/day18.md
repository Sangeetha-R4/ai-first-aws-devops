# Day 18 — S10: Modules, remote state, import, secrets

**Date:** Tue 8 Dec 2026
**Session:** S10 (plan session 10 of 37)
**Account:** `977099009814` · **Region:** `ap-south-1` · AWS provider `~> 6.0`

---

## The ticket

> The `payments` VPC works, but it's a one-off.
>
> 1. **It can't be reused** — a second environment means a duplicated folder.
> 2. **The state is on one laptop** — one dead disk and the account is orphaned from its own infrastructure.
> 3. **We'll soon hold configuration that contains credentials.** No secrets in state, no secrets in Git.

Six blocks. Two of them turned into real findings.

---

## Block 1 — extracting the module

```
terraform/
├── modules/vpc/      main.tf · variables.tf · outputs.tf   ← no provider, no terraform block
└── vpc/              main.tf · variables.tf · outputs.tf   ← the root: provider + module calls
```

**The interface, and the rule that produced it:**

> a value that MUST differ per call → required, **no default**
> a value with a safe default → optional, **with default**
> region / profile / provider → **not here at all**

| Variable | Required? | Why |
|---|---|---|
| `vpc_cidr` | **yes** | two environments sharing a CIDR produce VPCs AWS will never let you peer — and nothing warns you |
| `name_prefix` | **yes** | duplicate prefixes make environments indistinguishable in cost reports |
| `environment` | **yes** | drives the `Env` tag |
| `az_count` | no, `2` | a sensible default; a wrong guess is harmless |
| `app_port` | no, `8080` | same |

**`region` and `profile` were removed entirely.** A child module inherits the caller's provider. Declaring them there either errors demanding `providers = { aws = aws }`, or silently creates a second AWS connection inside a box that is supposed to be about VPCs.

### The design bug found during extraction

```hcl
Env = "lab"                        ← hardcoded in the module
Ticket = "S9-isolated-vpc"         ← a session identifier
```

**A module with a hardcoded environment is single-tenant.** Call it twice and both come back tagged `Env = lab`. `environment` became a required input, and `Ticket` was deleted.

**The test for whether something belongs in a reusable module:** *would a second user of this module want it?* A session identifier fails that test immediately.

---

## Block 2 — two environments from one module

```hcl
module "vpc_dev" {
  source      = "../modules/vpc"
  vpc_cidr    = "10.6.0.0/16"
  name_prefix = "payments-dev"
  environment = "dev"
}

module "vpc_prod" {
  source      = "../modules/vpc"
  vpc_cidr    = "10.8.0.0/16"
  name_prefix = "payments-prod"
  environment = "prod"
}
```

**`Plan: 40 to add`** — 20 per environment, every address prefixed `module.vpc_dev.` or `module.vpc_prod.`

Verified after apply:

```
env    cidr          vpc id
prod   10.8.0.0/16   vpc-03408c91316c75ce4   payments-prod-vpc
dev    10.6.0.0/16   vpc-00e535f611763d564   payments-dev-vpc
```

**Eight subnets, four per environment, derived independently:**

```
dev  10.6.0.0/24 public · 10.6.1.0/24 public · 10.6.2.0/24 private · 10.6.3.0/24 private
prod 10.8.0.0/24 public · 10.8.1.0/24 public · 10.8.2.0/24 private · 10.8.3.0/24 private
```

**The only difference between the environments is the CIDR and the names.** That is the test of a working module: if you find yourself passing anything else, the interface is wrong.

---

## Block 3 — remote state, and the circular dependency

```
the S3 backend needs a DynamoDB lock table
the lock table should be created by Terraform
Terraform's state lives in the S3 backend
```

**You cannot bootstrap a backend with itself.** Solution: `terraform/bootstrap/` — a directory that keeps its **own local state**, is applied once, and creates only the missing piece (the lock table; the bucket came from S7).

> **The rule that generalises:** the thing that holds your state cannot be managed by the thing whose state it holds. Everything else can be code. This one layer has to bootstrap itself.

```hcl
resource "aws_dynamodb_table" "state_lock" {
  name         = "portfolio-tfstate-lock"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }
}
```

**Two hard requirements:**
- **`hash_key = "LockID"`** — Terraform's S3 backend is hardcoded to that attribute name. Get it wrong and locking silently does nothing: no error, no protection.
- **billing `PAY_PER_REQUEST`** — a lock table is touched a handful of times per apply; provisioned capacity would be idle cost.
- **name must match `portfolio-*`** — `portfolio-write` scopes DynamoDB to `arn:...:table/portfolio-*`. A table called `tf-lock` is denied.

### FINDING 1 — a permission gap that only appears *after* a successful write

```
dynamodb:TagResource          ✅ allowed
dynamodb:ListTagsOfResource   ❌ NOT allowed
```

The provider creates the table, writes the tags, then **reads them back** to populate `tags_all`. The read is denied, so:

```
aws_dynamodb_table.state_lock: Creation complete
Error: listing tags for DynamoDB Table ... AccessDeniedException
resource marked TAINTED
```

**The apply fails after the resource already exists.** Removing the `tags` block does not help — the provider calls `ListTagsOfResource` on **every refresh**, tags or no tags. So **any `aws_dynamodb_table` resource is unmanageable with this identity.**

Recovery: `terraform untaint` (no effect on the error), then `terraform state rm` to release the table. The table stayed ACTIVE and correct — only Terraform's management of it was blocked.

**This does not block the backend**, because locking only needs `GetItem` / `PutItem` / `DeleteItem`.

### FINDING 2 — the policy refuses to edit itself

```
AccessDenied: iam:CreatePolicyVersion ... with an explicit deny
in an identity-based policy: policy/portfolio-write
```

**`portfolio-write` carries a self-protection clause** — it cannot grant itself more permissions, so a compromised session cannot escalate. Correct design, and it means **only root can add the missing action.**

### FINDING 3 — the backend does not inherit the provider's profile

```
Error: InvalidClientTokenId ... The security token in the request is invalid
```

```hcl
provider "aws" { profile = "portfolio" }     # ignored by the backend
backend "s3" { ... }                          # uses the SDK chain
```

**The S3 backend reads credentials from the standard AWS chain, not from the provider block.** Your `default` profile is invalid, so `terraform init` failed. Fix:

```bash
export AWS_PROFILE=portfolio     # or prefix every terraform command
```

### Result

```
s3://portfolio-tfstate-977099009814/vpc/terraform.tfstate   80.2 KiB
```

`init -migrate-state` wrote nothing at first, because the local state held zero resources. **State is flushed on the first apply**, not on migration.

---

## Block 4 — `terraform import`

Adopted the state bucket, which had been managed by CLI since S7 and by nothing since.

```
terraform import aws_s3_bucket.state portfolio-tfstate-977099009814
terraform import aws_s3_bucket_versioning.state portfolio-tfstate-977099009814
terraform import aws_s3_bucket_server_side_encryption_configuration.state portfolio-tfstate-977099009814
terraform import aws_s3_bucket_public_access_block.state portfolio-tfstate-977099009814
```

**Then the part that matters:**

```
Plan: 0 to add, 1 to change, 0 to destroy
  ~ aws_s3_bucket.state will be updated in-place
      ~ tags = { ... }
```

**Import does not make your configuration correct. It makes it truthful about what it does not know.** The drift was `tags`: my config claimed three, the bucket (created by CLI) had none. Applying reconciled it — in place, no destruction.

**And the line that makes this safe at all:**

```hcl
lifecycle {
  prevent_destroy = true
}
```

Without it, a mistaken `terraform destroy` in this directory deletes the bucket holding **every other stack's state**.

---

## Block 5 — secrets: the ARN travels, the value never does

**Terraform state is plain JSON in S3.** Anything in a resource attribute is in that file:

```hcl
# WRONG — a plaintext secret, forever, in state and in the bucket
resource "aws_ssm_parameter" "db" {
  value = "hunter2"
}
```

**So Terraform does not create the secret.** The value is owned by the application or a rotator. Terraform references the parameter, never its contents:

```hcl
locals {
  db_password_parameter = "/portfolio/payments/dev/db-password"
  db_password_arn = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${local.db_password_parameter}"
}
```

**A `data "aws_ssm_parameter"` source would also be wrong** — it fetches the decrypted value and writes it into state. The ARN is therefore **constructed from the name**, not queried.

**Proof, not assertion** — the parameter was created by CLI, then both state stores were searched for its value:

```
actual value length: 28 chars (not printed)
✅ not in vpc/terraform.tfstate (local)
✅ not in S3 state
```

The pattern carries into S13 unchanged:

```hcl
secrets = [{ name = "DB_PASSWORD", valueFrom = local.db_password_arn }]
```

**The ECS agent fetches and decrypts at container start. Terraform never sees the value.**

---

## Verification and teardown

**After apply — 2 environments live:**

```
payments VPCs: 2   (dev 10.6.0.0/16, prod 10.8.0.0/16)
subnets:       8   (4 per env: 2 public with public IPs, 2 private without)
```

**After destroy:**

```
Destroy complete! Resources: 40 destroyed.

payments VPCs:  0
total VPCs:     1   ← the default, untouched
total subnets:  3   ← baseline restored
```

**The three things that must survive — and did:**

| | Status |
|---|---|
| S3 state bucket `portfolio-tfstate-977099009814` | exists ✅ (`prevent_destroy` held) |
| DynamoDB `portfolio-tfstate-lock` | ACTIVE ✅ |
| SSM `/portfolio/payments/dev/db-password` | exists ✅ |

**State objects in S3:**

```
state-bucket/terraform.tfstate    6.5 KiB
vpc/terraform.tfstate             1.5 KiB   ← 0 resources after destroy
```

**Cost: £0.** Two VPCs, twenty free resources each, plus a lock table billed per request.

---

## Interview answers this session earns

**"Why a module and not a copy-paste?"**
> *"Because a copy drifts. Two folders means every future change is made twice, and the day one of them is missed is the day the environments differ in a way nobody documented. One module called twice means the difference between dev and prod is exactly two values — the CIDR and the name — and that difference is visible in the root, not buried in a file diff."*

**"How do you decide what a module takes as input?"**
> *"A value that must differ between calls is required with no default. A value with a safe default is optional. Region and profile aren't inputs at all — the module inherits the provider. And if a value must differ, giving it a default is actively dangerous: two VPCs silently sharing a CIDR produce infrastructure AWS will never let you peer, and the failure surfaces months later when you need it."*

**"How do you manage the state bucket itself?"**
> *"Bootstrapped separately, with its own local state, because you can't bootstrap a backend with itself. The bucket and the lock table are the one layer that can't be managed by the stack whose state they hold. And it carries prevent_destroy — without that, one mistaken destroy wipes every stack's state at once."*

**"Where do secrets live?"**
> *"Not in Terraform. State is plain JSON in S3, so anything in a resource attribute is in that file. The application or a rotator owns the value; Terraform only ever handles the parameter's name, and constructs the ARN rather than querying it — because even a data source writes the decrypted value into state."*

**"Tell me about a permission problem you hit."**
> *"I wrote a policy that allowed dynamodb:TagResource but not dynamodb:ListTagsOfResource. Terraform created the table, wrote the tags, then failed reading them back — so the apply failed after the resource existed, leaving it tainted. And I couldn't fix the policy from that identity, because it carried an explicit deny on iam:CreatePolicyVersion against itself. That deny is the right design; it meant the fix had to go through root."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why does the backend need its own credentials rather than the provider's? what surprised you about where the module boundary falls? which of the three findings would have cost you most in a real job, and why?)*
