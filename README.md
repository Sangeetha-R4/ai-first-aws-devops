# AI-First AWS DevOps — Portfolio

Hands-on work rebuilding production-grade AWS DevOps skills after a career break — building toward **Terraform + Docker + ECS + CI/CD**, with evidence for every claim in this repo.

> **Honest framing:** this is independent portfolio work, not professional experience. Each entry below is a lab I actually ran, with the real command output committed alongside it.

---

## What's in here

### `scripts/aws-cli/` — working operations tools

Three read-only tools, all with error handling, meaningful exit codes, and a **`--json` mode** so they can drive a pipeline instead of a human.

Full usage, exit-code tables and samples: [`scripts/aws-cli/README.md`](scripts/aws-cli/README.md)

**`health-check.sh`** — confirms identity and region, then inventories the account.

```bash
./scripts/aws-cli/health-check.sh --profile portfolio --region ap-south-1
```

```
=== IDENTITY ===
  [ OK ] arn     : arn:aws:iam::<account>:user/Athena
  [ OK ] account : <account>
  [ OK ] region  : ap-south-1

=== NETWORKING (VPCs) ===
  [ OK ] vpc vpc-xxxxxxxx  cidr=172.31.0.0/16  default=True

=== STORAGE (S3) ===
  [ OK ] bucket: portfolio-tfstate-<account>
```

Exit codes: `0` all clear · `1` warnings · `2` bad config · `3` auth failure.

**`log-summary.sh`** — counts a log file's lines by severity.

```bash
./scripts/aws-cli/log-summary.sh /var/log/app.log
```

```
=== LOG SUMMARY: /var/log/app.log ===
  total  : 7
  ERROR  : 2
  WARN   : 1
  INFO   : 4
```

Exit codes: `0` clean · `1` log contains errors · `2` bad input.

**`log_summary.py`** — the same tool, rewritten in Python (same output, same exit codes).

```bash
python scripts/aws-cli/log_summary.py testdata/app.log
```

```
=== LOG SUMMARY: testdata/app.log ===
  total  : 7
  ERROR  : 2
  WARN   : 1
  INFO   : 4
```

Two implementations of one design — used to prove the concepts transfer across languages.

All scripts are read-only by design and were tested against their failure paths, not just the happy path. Each supports `--json` for machine consumption:

```bash
./scripts/aws-cli/log-summary.sh --json testdata/app.log
# {"file":"testdata/app.log","total":7,"error":2,"warn":1,"info":4}
```

Committed sample output is in [`lab-log/samples/`](lab-log/samples) — so the results are visible without running anything.

### `app/` — the service

| File | What it is |
|---|---|
| `main.py` | Flask service. `GET /` returns a JSON identity; `GET /healthz` returns `200 ok`. Listens on **`0.0.0.0:8080`** (`0.0.0.0`, not `127.0.0.1`, or the published port reaches nothing) and takes `PORT` from the environment. |
| `Dockerfile` | **Two stages.** `python:3.12-slim` builder installs dependencies with `--prefix=/install`; the runtime stage copies only those packages, then the code. Runs as **`uid=10001(appuser)`**, carries a **`HEALTHCHECK`** written in `python -c` (slim has no curl), and copies `main.py` explicitly rather than `COPY . .` so unrelated files can't bust the dependency cache. |
| `requirements.txt` | `flask==3.1.*` — pinned, so two builds a month apart don't silently differ. |
| `.dockerignore` | Excludes `__pycache__`, venvs, `.env`, `*.pem`, `*.key`. **A secret copied into a layer cannot be removed by deleting it later** — this file is a security control, not just a size one. |

**1.14 GB → 124 MB. `uid=0(root)` → `uid=10001(appuser)`.** Both measured, in [`lab-log/day19.md`](lab-log/day19.md).

### `terraform/` — infrastructure as code

| Path | What it is |
|---|---|
| `terraform/minimal/` | First Terraform configuration. Builds a VPC (`10.0.0.0/16`), one public subnet (`10.0.1.0/24`), an internet gateway, a route table, a default route to the IGW, and the route-table association — **6 resources**, in dependency order. |
| `terraform/vpc/` | **S9 + S10 — the root.** Two environments, `dev` `10.0.0.0/16` and `prod` `10.8.0.0/16`, **built by calling the same module twice with `for_each`**. Provider config, `default_tags` and the module call only — **no resources of its own**. State lives in **S3** (`rebuild/terraform.tfstate`) with **DynamoDB locking**, and the backend block carries its own `profile` because a backend is initialised before the provider exists. |
| `terraform/modules/vpc/` | **The reusable module** — 1 data source + 9 resource blocks → **17 resources at `az_count = 3`**, **four inputs, three outputs**. No `provider` and no `terraform` block, because a child module inherits the caller's provider — which is also why `default_tags` still reaches every resource inside it. **All four inputs are required, none has a default:** a default inside a child module is invisible at the call site, so the caller would never learn what it chose. |
| `terraform/bootstrap/` | The one layer that **cannot** be managed by the stack whose state it holds: creates the DynamoDB lock table, with its own local state. Demonstrates the circular dependency behind every remote backend. |
| `terraform/state-bucket/` | The S3 state bucket, adopted with **`terraform import`** rather than recreated — and carrying **`prevent_destroy`**, because one mistaken destroy would wipe every stack's state at once. |

**What it demonstrates**

- **References are the dependency graph** — Terraform orders work from what resources *depend on*, not from the order they're written. IGW, route table and subnet all reference only the VPC, so they're created **in parallel**; the route and association wait.
- **Reading a plan before applying it** — `+` create, `~` update in place, `-` destroy, **`-/+` destroy-and-recreate (the dangerous one)**, and `(known after apply)`.
- **State is the source of truth and is never committed** — 13 KB with resources, **401 bytes after destroy**. `.gitignore` covers `*.tfstate`, `*.tfstate.*` and `.terraform/`.
- **`.terraform.lock.hcl` IS committed** — it pins the provider version and checksums so every machine resolves the same provider (AWS `6.75.0`).
- **Applying proves nothing; verifying does** — every resource was confirmed from the AWS CLI (`State: available`, `0.0.0.0/0 → igw-* active`, `Main=False`), then destroyed and re-verified at zero on three separate counts.
- **`moved` changes addresses without touching resources** — nine resource-level blocks re-addressed **17 live resources** (`plan` → `0/0/0`, then `apply` → `0/0/0`); adding `for_each` then made all nine invalid and replaced them with **one module-level move**, `module.vpc` → `module.vpc["dev"]`, because the addresses underneath are relative.
- **`moved` is enacted by `apply`, never by `plan`** — the plan promises the re-addressing and reports zero; `state list` keeps the old paths until the apply runs.
- **`default_tags` cannot carry a per-environment value** — it is provider-level, so `Environment` moved into the module and is merged per resource, while the five genuinely constant keys still arrive from the provider with no tag code in the module. **The production answer is a root and a state per environment**, because prod usually lives in a different AWS account and one state cannot hold two identities.
- **`sensitive` redacts display, not storage** — the value was grepped in plaintext out of the S3 state object, and `terraform show -json tfplan` hands it back as well. State and plan artefacts are treated as sensitive material.
- **`plan -out` closes the gap between reviewed and applied** — a saved plan applied after the configuration changed applied the *old* value, because a plan file is a decision already taken.
- **The four resources AWS creates with every VPC** — default security group (closed), default NACL (open), main route table, DHCP options. You don't ask for them; `destroy` shows them going.

**Cost: zero.** Two VPCs and 34 resources are standing — no NAT gateway, no instances, no load balancer, no public IPv4 — so the monthly bill is nil. Teardown happens with S13, when the ALB and tasks are part of the same stack.

### `lab-log/` — the evidence

One file per session: the commands actually run and the output actually returned. No paraphrasing — real terminal output.

| Entry | Topic |
|---|---|
| `day1.md` | Linux fundamentals — permissions, processes, disk/memory, logs |
| `day2.md` | Networking — interfaces, DNS, connectivity, ports, client/server |
| `day2-git.md` | Git — commit, branch, merge, rollback, push |
| `day3.md` | AWS CLI — identity, `--query`, inventory, IAM troubleshooting |
| `day4.md` | Bash scripting — first script written from scratch |
| `day6.md` | Python — porting the script; YAML and its silent-parse dangers |
| `day7.md` | Linux administration — SSH key auth, users, sudo, PATH, services |
| `day8.md` | AWS depth — IAM policies, security groups vs NACLs, CloudWatch, AccessDenied |
| `day9.md` | CP Domain 1 + 4 — cloud concepts, pricing models, Free Tier, Organizations, support plans |
| `day10.md` | CP Domain 2 — shared responsibility, IAM hygiene, encryption/KMS, detection, secrets, compliance |
| `day11.md` | CP Domain 3 part 1 — compute families, Lambda limits, S3 classes, EBS types, RDS vs Aurora vs DynamoDB |
| `day12.md` | CP Domain 3 part 2 — VPC, Route 53 policies, CloudFront/OAC, SQS vs SNS, management services |
| `day13.md` | VPC deep — route tables decide public/private, main route table inheritance, NAT vs endpoints, Route 53, Session Manager, 3-tier design |
| `day14.md` | Linux troubleshooting — load vs cores (`r` vs `b`), OOM + exit 137, **`df -h` vs `df -i`**, gp2 vs gp3 I/O, `curl -v` four failure stages, `strace`; **3 blind scenarios diagnosed** (CPU spin, leaked disk space, OOM) |
| `day15.md` | jq on real account data · **scoped IAM write policy** (region deny by positive service list, IAM by resource name, 2 bugs caught pre-attach) · first AWS write (S3 state bucket) · `--json` on all three toolkit scripts + README + committed samples |
| `day16.md` | **Terraform fundamentals** — references as the dependency graph, reading plan symbols, state anatomy and why it's never committed, **first `apply` (6 resources) and `destroy`, both verified from the CLI**; the four resources AWS creates with every VPC |
| `day17.md` | **S9 brownfield ticket — an isolated VPC from a written requirement, not a lesson.** `10.0.0.0/16` chosen against a live `172.31.0.0/16`; **4 subnets derived with `cidrsubnet` (2 tiers × 2 AZs)**; public tier with an IGW route, **private tier with no default route at all**; **security groups referencing each other — task SG returns zero CIDRs and a single source group**. 20 resources applied, verified from the CLI, destroyed, and the teardown proved on four independent counts. **7 of those resources — the ALB and task security-group pair and their five rules — were later moved to S13 on review** (see `day21.md`) |
| `day18.md` | **S10 — modules, remote state, import, secrets.** Extracted the VPC into a reusable module and called it twice (**40 resources, two environments**); built the **bootstrap layer** for the DynamoDB lock table and moved state to S3; adopted the state bucket with **`terraform import`** and reconciled the drift it exposed; proved a secret never enters state. **Three real findings:** a policy gap (`TagResource` allowed, `ListTagsOfResource` denied → apply fails *after* creating), a **self-protection clause** denying `iam:CreatePolicyVersion` against the policy itself, and the backend **not inheriting the provider's profile** |
| `day19.md` | **S11 — Docker.** A Flask service (**8080, `/healthz`, logs to streams**) containerised twice: a deliberately naive Dockerfile at **1.14 GB running as root**, then a two-stage `-slim` build at **124 MB running as `uid=10001`** with a working `HEALTHCHECK`. **The layer-cache cost measured:** 4.5s cached vs 25.9s after a one-line code change, because `COPY . .` sat above `pip install`. Plus proved tags are mutable pointers and `latest` means nothing |
| `day20.md` | **S12 — ECR.** A private repository with **tag immutability and scan-on-push set at creation**; the image tagged with the **commit SHA** (`3dd3a6c`) rather than a counter, because under immutability a counter can only ever be used once. Pushed, verified from the registry **by digest**, then **immutability proven** — the first attempt proved nothing, since an identical manifest is accepted; the real test is different content under the same tag, which returned `tag invalid … cannot be overwritten`. **Scan: 37 findings — 0 CRITICAL, 17 HIGH — all base-image debt** (openssl, util-linux) out of **87 inherited OS packages**, and **basic scanning is blind to pip packages**. Lifecycle policy on untagged images, where **`countUnit: "days"` is required** with `sinceImagePushed` despite the docs calling it optional. Plus a full-history credential sweep and two findings |
| `day21.md` | **Terraform remainder — and a design correction.** Chunk 4 (two security groups + five rules) was walked, then **removed on review**: nothing in the repo attached them, and *a security group attached to nothing enforces nothing*. The pair, their five rules and `var.app_port` **moved to S13**, where they are attached at creation — the network module no longer knows `alb`, `task` or `app_port`. **Six outputs that nothing consumed were deleted**, including two claimed to exist "to be checked" when the S9 verification used `describe-*`, never `terraform output`. Stale local state removed; `bootstrap/`'s kept, because it is the only copy of the lock table. **Verified: `validate` clean, `plan` → 26 to add (13 per environment, was 20), 725 → 602 lines.** |
| `day22.md` | **S9 rebuilt from the ticket — with no answer key.** On branch `rebuild/terraform` with **7 answer-key files deleted** (`92f4542`), so all 17 resources were written from the provider docs and the ticket alone: `10.0.0.0/16`, **3 AZs**, six `/24`s **paired one public + one private per zone**, **public tier routed to an IGW, private tier carrying the local route and nothing else** — privacy expressed as an *absent* `aws_route`, not a blackhole. **Predicted 17 before the first block; got 17.** Cost tags written once in `locals` and applied by `default_tags`, verified by the asymmetry — `tags` unchanged while `tags_all` grew. **Four false greens recorded:** `validate` passed three broken configurations (it evaluates neither `validation` blocks nor index expressions) and one plan reported "No changes" with zero resources declared. Plus a stale `.terraform/terraform.tfstate` that broke *every* command with *"Backend initialization required"* while `init -reconfigure` reported success, and `describe-tags` returning **8 subnets when 6 existed** — two of them `InvalidSubnetID.NotFound`. **17 destroyed, four zeros, default VPC untouched.** |
| `day23.md` | **S10 rebuilt — the module, the move, and the state that changed house.** The hand-written VPC extracted into `modules/vpc/` (3 inputs, 3 outputs, **no provider inside**) and **17 live resources re-addressed with nine `moved` blocks** — `plan` → `0/0/0`, `apply` → `0/0/0`, and **the addresses still on the old paths until that apply: `moved` is enacted by apply, not by plan.** Then the same module called twice with **`for_each` over dev + prod**, which replaced those nine blocks with **one module-level move** and produced **17 to add, not 34**. **`default_tags` cannot carry a per-environment value** — `Environment` moved out of the provider into the module and merged per resource, with the production alternative (a root and a state per environment, because prod usually lives in another account) recorded and justified. **State migrated local → S3 — and `-migrate-state` configured the backend without copying the state**, leaving 17 resources in `.backup` and an empty bucket whose plan was to duplicate the VPC; recovered with `state push`, verified three ways. **`sensitive` proved to redact display only** — the value grepped in plaintext out of the S3 state, and `show -json tfplan` hands it back too. **`plan -out` proved that a saved plan beats an edited config.** |
| `day24.md` | **SSH access — a runbook proved by its failures, delivered through the repo's first pull request.** The Day 7 `sshlab` container was dead (`Exited 137`, eight weeks old) and the evidence with it; rebuilt as an **ed25519 keypair + `openssh-server` in `ubuntu:24.04` on `-p 2222:22`**, key-based auth, captured session. **Three failures reproduced from live tests rather than memory:** world-writable `authorized_keys` (666) or `.ssh` (777) → `Permission denied (publickey,password)`; a wrong port → `Connection refused`; a stopped `sshd` behind a published port → `Connection closed`. **A correction is recorded**: `chmod 644` does **not** break key auth — `StrictModes` rejects what others can **write**, not what they can **read**, so the rule protects host integrity rather than the secrecy of a public key. Also reads the evidence properly: `uname -sr` reporting the **host** kernel (`microsoft-standard-WSL2`) because a container is not a VM, and `whoami` vs `id` disagreeing under LDAP. **GAP-2: PR [#1](https://github.com/Sangeetha-R4/ai-first-aws-devops/pull/1)** — branch → review → merge. |

---

## Skills demonstrated so far

| Area | Evidence |
|---|---|
| **Linux** | File permissions (`chmod`), process control (`ps`/`kill`), disk & memory analysis, log filtering |
| **Networking** | Interface/IP inspection, connectivity vs DNS isolation, port inspection, client-server model |
| **Git** | Three-stage workflow, branching and merging, rollback, `.gitignore` hygiene; **pull requests end to end** — branch → commit → push → `gh pr create` → **read your own diff** (`gh pr diff`) → review → merge, with the base branch recording who looked |
| **AWS CLI** | Named profiles, identity verification, JMESPath `--query`, read-only inventory |
| **IAM** | Diagnosed and fixed a real `AccessDenied` — least privilege, narrow policies over broad ones |
| **Bash** | Validation, exit codes, error handling, functions, loops, fail-fast design |
| **Python** | `sys.argv`/`sys.exit`, `with open()`, f-strings, `Counter`, guard clauses; YAML parsing |
| **Linux administration** | SSH key auth (`sshd`, StrictModes, `authorized_keys`), user/group management, `sudo`, PATH, systemd vs containers |
| **AWS networking security** | Security groups (stateful, allow-only, union) vs NACLs (stateless, ordered, allow+deny); debug order routes → NACL → SG |
| **CloudWatch** | Log groups/streams/events, retention as cost control, metric filter patterns, alarm anatomy |
| **Cloud concepts** | Six advantages, CapEx vs OpEx, IaaS/PaaS/SaaS responsibility split, 6 Well-Architected pillars, 6 CAF perspectives, regions vs AZs vs edge locations |
| **AWS cost & governance** | Pricing models (On-Demand/RI/Savings Plans/Spot), Free Tier arithmetic, TCO, Organizations + SCP ceiling, Budgets vs Cost Explorer vs CUR, support plan tiers |
| **AWS security practice** | Shared responsibility by service type, root/MFA/password-policy hygiene, SSE-S3 vs KMS vs SSE-C, envelope encryption, CloudTrail vs Config vs GuardDuty vs Inspector vs Macie, Shield vs WAF, Secrets Manager vs Parameter Store |
| **Linux troubleshooting** | Load average vs core count, and why `vmstat` `r` beats it (`b` = blocked on I/O); OOM killer and exit-137 forensics; **`df -h` vs `df -i`** inode exhaustion; `iostat` `%util`/`await` and the gp2 3-IOPS-per-GB trap; fd limits; `strace` and `EINPROGRESS` → `SO_ERROR`; **three faults diagnosed blind** (CPU saturation, leaked disk space, OOM) |
| **Service reachability** | `curl -v` four failure stages (DNS → TCP → TLS → HTTP); refused vs timed-out as a firewall-vs-dead-service discriminator; per-stage timing with `curl -w`; `nc -zv` and `dig @8.8.8.8` isolation |
| **VPC design & routing** | Proved public-or-private is decided by the route table alone, and that unassociated subnets inherit the VPC's **main** route table; NAT Gateway vs VPC endpoints with cost arithmetic; Route 53 alias vs CNAME at the apex; Session Manager over bastion; designed a 3-tier VPC on paper |
| **jq / JSON processing** | `select`, `group_by`/`map`, `@tsv`/`@csv`, string interpolation and `--arg` on real `describe-*` output; `-r` semantics and the `InvalidSubnetID` failure it prevents; `-e` for CI gating |
| **IAM policy authoring** | Wrote and validated a scoped write policy: region deny via a **positive service list** (avoids breaking `sts`/`iam` global endpoints), IAM scoped by resource ARN to `portfolio-*`, explicit deny guardrails on credential and account operations; distinguished implicit from explicit deny |
| **Terraform (VPC → modules → remote state)** | HCL, provider pinning, **references as a dependency graph**, plan symbols incl. `-/+`; `cidrsubnet()`-derived subnetting across **three AZs**; **module extraction with a deliberate interface** (required-with-no-default vs provider settings excluded, and why a default inside a child module is invisible at the call site); **`for_each` over a map of environments** with `each.key` / `each.value`; **`moved` blocks at both levels** — nine resource-level moves, then a single module-level move once `for_each` arrived — and the fact that **`moved` is enacted by `apply`, not `plan`**; **S3 backend + DynamoDB locking** (`dynamodb_table`, deprecated in favour of `use_lockfile`), the bootstrap circular dependency and the `LockID` requirement, and a backend that must carry its own `profile`; **`-migrate-state` vs `-reconfigure`** — including a migration that configured the backend without copying the state, recovered with `state push` and verified three ways; **`sensitive` and what it does not do** (display, not storage — proved by grepping the value out of the state); **`plan -out`** and why a saved plan beats an edited config; **`terraform import`** with drift reconciliation and `prevent_destroy`; **secrets kept out of state entirely** by passing an ARN rather than a value |
| **Docker** | **Two-stage build cutting 1.14 GB → 124 MB**; **layer ordering by change frequency, with the cost measured** (4.5s cached vs 25.9s on a one-line change); **non-root `USER` with a fixed UID**, proven with `id`; `HEALTHCHECK` written in `python -c` because `slim` ships no curl; `.dockerignore` as a **security** control (a file in a layer cannot be removed by deleting it later); `0.0.0.0` vs `127.0.0.1` binding and why `-p` silently fails; **tags are mutable pointers and `latest` means nothing** |
| **Container registry & supply chain** | **Private ECR** with immutability and scan-on-push configured **at creation** rather than after the first push; **commit-SHA tagging** instead of counters, and why immutability makes a counter single-use; verified the pushed artefact by **digest** rather than by the tag; **immutability proved by rejection**, with the registry confirmed unchanged afterwards; read the scan and separated **17 HIGH of base-image debt** from application risk; **basic scanning covers OS packages only — language dependencies are invisible to it**; lifecycle policy on untagged images with a **preview** showing 0 would expire; full-history secret sweep (`git log --all -S`) rather than a tree-only grep |
| **Safety practice** | Read-only tooling for day-to-day operations; account writes only through a scoped, region-locked policy; identity confirmed before every operation; no secrets or account IDs committed |

---

## Approach

Deliberate choices, because these are the habits that matter in operations:

- **Read-only by default; writes only by explicit scope.** The AWS tools here only call `describe`/`list`/`get`. Account changes go through a **separately scoped write policy** — region-locked to `ap-south-1`, IAM limited to resources named `portfolio-*`, with an explicit deny on account-level and credential operations — and only from Terraform. Read-only tooling and scoped write access are different decisions, made deliberately.
- **Identity before action.** Every script proves which account it's talking to before touching anything. Working in the wrong account is how people destroy things.
- **Exit codes are the product.** Pretty output is for humans; the exit code is what automation reads. Distinct codes for distinct failure types.
- **Evidence over assertion.** Every lab-log entry contains real output. If it's claimed here, it ran.
- **Failure paths tested too.** A script that only works when everything's fine isn't finished.

---

## Roadmap

Currently in the foundations phase. Next milestones, in order:

- [x] Linux fundamentals + administration (SSH, users, services), networking, Git
- [x] AWS CLI read-only operations + first scripts
- [x] Python tooling + YAML
- [x] Linux troubleshooting methodology — load, memory, disk, inodes, I/O, reachability
- [x] AWS Cloud Practitioner domains 1–4 (study only — no certificate taken)
- [x] Scoped IAM write policy + Terraform state backend
- [x] Terraform fundamentals — 6 resources applied, verified from the CLI, destroyed and confirmed at zero
- [x] **A two-tier VPC from a brownfield ticket** — **13 network resources** (20 at the time; the security-group pair was moved to S13 on review — *a group attached to nothing enforces nothing*), `cidrsubnet`-derived subnets across 2 AZs, private tier with no route out, verified and torn down on a live account
- [x] **Terraform modules + remote state with locking** — one module called twice (40 resources, two environments), S3 backend with DynamoDB locking, a bootstrapped lock table, `terraform import` to adopt the state bucket, and secrets proven absent from state
- [x] Docker — multi-stage builds, non-root user, `HEALTHCHECK`, layer ordering; **1.14 GB → 124 MB** with the cache cost measured
- [x] **Container registry — private ECR with immutable tags, scan on push, and an untagged-image lifecycle policy; image tagged by commit SHA and verified by digest**
- [ ] ECS Fargate deployment
- [ ] GitHub Actions CI/CD with OIDC
- [ ] Observability + runbooks
- [ ] AI-assisted incident triage with evaluation

---

## Repo conventions

- `lab-log/` — public. Session evidence, real output.
- `scripts/` — public. Working tools.
- `ecr/` — public. Container-registry configuration as code.
- `docs/` — private (gitignored). Personal study notes. Three study-note files were committed in the first two commits, before the directory was ignored; they remain in history and contain no credentials.

**No credentials are committed.** Verified across the full history, not only the current tree: no access keys, no secret keys, no private keys, no tokens, no `.env` / `.pem` / `.key` files.

**Account IDs are not redacted.** Captured CLI output contains the account ID inside ARNs and bucket names (`arn:aws:iam::<account-id>:user/...`). It is an identifier, not a credential — it appears in every permission error — and the evidence is more useful left as captured than rewritten.

AWS access uses a named CLI profile with two layers of permission: read-only policies for the inventory and scripting tools, plus a scoped write policy (region-locked to `ap-south-1`, IAM limited to `portfolio-*`, explicit denies on credential and account operations) used only for Terraform. The write policy is kept in `docs/`, which is gitignored — only its design is described publicly.