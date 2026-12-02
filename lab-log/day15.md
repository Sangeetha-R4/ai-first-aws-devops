# Day 15 — jq, IAM write policy, and the first real write to AWS

**Date:** 2026-12-02 (plan session 7)
**Goal:** close three gaps at once — JSON tooling, portfolio presentation, and **write access to AWS**.
**Outcome:** all three closed. **The account stopped being read-only.**

---

## Part 1 — jq

### Why jq when `--query` already works

| | `--query` (JMESPath) | `jq` |
|---|---|---|
| Runs | **inside the AWS CLI** | **as its own program** |
| Input | the CLI's response | **any JSON from any pipe or file** |
| `curl` output | ❌ | ✅ |
| log files | ❌ | ✅ |
| CI scripts | awkward | **the standard** |

**`--query` is a convenience inside one CLI. `jq` is the JSON tool.** Real pipelines need jq:

```bash
curl -s $API/health | jq -r '.status'
kubectl get pods -o json | jq -r '.items[] | select(.status.phase!="Running") | .metadata.name'
docker inspect $ID | jq -r '.[0].State.OOMKilled'
```

### The mental model

```
json ──▶ [ .  .a  .a[]  |  select  map  group_by  {…} ] ──▶ json
```

| Syntax | Means |
|---|---|
| `.` | identity — output the input unchanged |
| `.key` | field access |
| `.[0]` | array index |
| `.[]` | **iterate — one output per element** |
| `\|` | pipe to the next filter |
| `{a: .b}` | construct a new object |
| `[.a, .b]` | construct a new array |
| `select(cond)` | filter |
| `-r` | **raw output — strip the JSON quotes** |

### `-r` — the flag that matters most

```bash
jq '.Subnets[0].SubnetId' subnets.json       # → "subnet-041c0ad7394519fd1"
jq -r '.Subnets[0].SubnetId' subnets.json    # → subnet-041c0ad7394519fd1
```

**Without `-r`, the quotes become part of the value:**

```bash
SUBNET=$(jq '.Subnets[0].SubnetId' subnets.json)
aws ec2 describe-subnets --subnet-ids $SUBNET
```

```
An error occurred (InvalidSubnetID.NotFound): The subnet ID
'"subnet-041c0ad7394519fd1"' does not exist
```

**The quotes travelled into the variable.** Failures this causes:

| Failure | Cause |
|---|---|
| `InvalidSubnetID` | quotes in the ID |
| `if [ "$X" == "yes" ]` never true | comparing `yes` to `"\"yes\""` |
| double-encoded JSON | quoted output nested inside another `jq` |

**Rule: `-r` for anything used as a value. Omit it only when building JSON.**

### Array `[...]` vs stream

| Form | Output | Valid JSON? |
|---|---|---|
| **`[.Subnets[] \| {...}]`** | **one array, 3 objects** | ✅ **yes — one document** |
| `.Subnets[] \| {...}` | **3 separate documents** | ❌ **no — a stream** |

```
with brackets:  [ {...}, {...}, {...} ]
without:        {...} {...} {...}
```

**The consequence:**

```bash
jq '[.Subnets[] | {id: .SubnetId}]' f.json | jq 'length'   # → 3
jq '.Subnets[] | {id: .SubnetId}' f.json | jq 'length'     # → 1, 1, 1
```

**The second asks a different question** — it counts each *object's keys*, not the array.

| Use the stream when | Use the array when |
|---|---|
| line-by-line in a `while read` loop | **saving a file others will parse** |
| piping into another `jq` that iterates | counting elements |
| appending to a log | sending to an API expecting a document |

### Why reshape at all

**The subnet object has 18 fields; three were named.**

| Reason | Detail |
|---|---|
| **Signal** | 15 of 18 are noise (`Ipv6Native`, `EnableDns64`, `BlockPublicAccessStates`…) |
| **Stable schema** | rename `SubnetId` → `id` and downstream code survives a provider change |
| **Size** | 18 fields × 3 → 3 fields × 3 |
| **Flattening** | **`@csv` / `@tsv` require flat arrays**, not nested objects |

### The six filters, on real account data

**1. Length**

```bash
jq '.Subnets | length' subnets.json      # → 3
```

**2. Iterate + raw**

```bash
jq -r '.Subnets[].SubnetId' subnets.json
```
```
subnet-0a655b690b17577bb
subnet-041c0ad7394519fd1
subnet-01e7d017da42f45d0
```

**3. Reshape**

```bash
jq '[.Subnets[] | {id: .SubnetId, cidr: .CidrBlock, az: .AvailabilityZone}]' subnets.json
```

**4. `select`**

```bash
jq -r '.Subnets[] | select(.MapPublicIpOnLaunch == true) | .SubnetId' subnets.json
```

**Three lines — all subnets public**, reproducing the Day 13 finding from code.

**`select` passes the whole object through when the condition is true, and drops it when false.** It filters, it does not reshape.

**Multi-condition and string matching:**

```bash
jq -r '.Subnets[] | select(.AvailabilityZone == "ap-south-1a" and .MapPublicIpOnLaunch == true) | .SubnetId' f.json
jq -r '.Subnets[] | select(.CidrBlock | startswith("172.31.3")) | .SubnetId' f.json
```

**5. Aggregate**

```bash
jq '[.Subnets[].AvailabilityZone] | group_by(.) | map({az: .[0], count: length})' subnets.json
```
```json
[
  { "az": "ap-south-1a", "count": 1 },
  { "az": "ap-south-1b", "count": 1 },
  { "az": "ap-south-1c", "count": 1 }
]
```

**Each count is 1 because the three subnets are in three different AZs.**

**Step by step:**

```
[.Subnets[].AvailabilityZone]
  → ["ap-south-1c","ap-south-1b","ap-south-1a"]        one flat array

group_by(.)
  → [["ap-south-1a"],["ap-south-1b"],["ap-south-1c"]]  array of arrays
     ↑ group_by SORTS first, then groups equal values

map({az: .[0], count: length})
  → each element is a GROUP (an array)
     .[0]   = first item in the group = the AZ name
     length = how many are in the group
```

**`.[0]` works because every element of a group is identical** — the first gives you the group key. **Two subnets in `1a` and one in `1b` would show `count: 2` and `count: 1`.**

**6. Interpolation + export**

```bash
jq -r '.Subnets[] | "\(.SubnetId) is \(.CidrBlock) in \(.AvailabilityZone)"' subnets.json
```
```
subnet-0a655b690b17577bb is 172.31.16.0/20 in ap-south-1c
subnet-041c0ad7394519fd1 is 172.31.0.0/20 in ap-south-1b
subnet-01e7d017da42f45d0 is 172.31.32.0/20 in ap-south-1a
```

```bash
jq -r '.Subnets[] | [.SubnetId, .CidrBlock] | @tsv' subnets.json
```
```
subnet-041c0ad7394519fd1	172.31.0.0/20
subnet-0a655b690b17577bb	172.31.16.0/20
subnet-01e7d017da42f45d0	172.31.32.0/20
```

**Tab-separated, no quotes, one row per subnet** — ready for `for /f` in cmd, `while read` in bash, or Excel.

### The two script patterns

**`--arg` — pass a shell value in safely**

```bash
jq -r --arg az "$AZ" '.Subnets[] | select(.AvailabilityZone == $az) | .SubnetId' subnets.json
```

**Never string-concatenate a shell variable into a jq program** — it breaks on quotes and is an injection risk.

**`-e` — exit code from the result**

```bash
jq -e '.Subnets | length > 0' subnets.json && echo "has subnets"
```

**`-e` sets exit `0` when the last output is truthy, `1` when falsy.** That is what makes jq usable as a CI test:

```bash
jq -e '.status == "healthy"' health.json && deploy.sh || rollback.sh
```

---

## Part 2 — IAM write policy (the gate)

### The situation

`Athena` had four read-only policies. `terraform apply` would fail on the first `CreateVpc`. **A policy was needed before session 8 could exist.**

### Design: 3 Denies + 9 Allows

| Sid | Effect | Scope |
|---|---|---|
| `DenyRegionalServicesOutsideApSouth1` | Deny | 16 regional services, outside `ap-south-1` |
| `DenyAccountLevelAndCredentialChanges` | Deny | `organizations:*`, `account:*`, IAM **user**/**credential** creation, MFA changes |
| `DenyIamOnNonPortfolioResources` | Deny | role/profile actions on anything **not** `portfolio-*` |
| `AllowEc2AndNetworkInRegion` | Allow | `ec2:*` in-region |
| `AllowContainersAndRegistryInRegion` | Allow | `ecs:*`, `ecr:*`, `elasticloadbalancing:*`, `application-autoscaling:*` |
| `AllowObservabilityInRegion` | Allow | `logs:*`, `cloudwatch:*`, `sns:*`, `sqs:*` |
| `AllowRdsAndSecretsInRegion` | Allow | `rds:*`, `secretsmanager:*`, `ssm:*`, `kms:*` |
| `AllowS3PortfolioBuckets` | Allow | bucket + object CRUD on `portfolio-*` |
| `AllowS3ListBucketsAndLocate` | Allow | `ListAllMyBuckets` (no resource-level support) |
| `AllowTerraformStateLocking` | Allow | DynamoDB on `table/portfolio-*` |
| `AllowIamForPortfolioRoles` | Allow | role/profile CRUD + `PassRole` on `portfolio-*` |
| `AllowStsForProviderAuth` | Allow | `GetCallerIdentity`, `AssumeRole` |

### The region guardrail — the important design decision

**Question asked: should we deny everything outside `ap-south-1`?**

**Answer: yes — but NOT with a blanket `Deny *`.**

**Why the blanket version fails:**

| Service | Endpoint | Consequence of denying it |
|---|---|---|
| **`sts`** | global / `us-east-1` | **Terraform calls `GetCallerIdentity` first to validate credentials** → auth fails before anything runs |
| **`iam`** | `us-east-1` | role creation denied |
| **`s3`** | global namespace | `ListAllMyBuckets` denied |

```json
{"Effect":"Deny","Action":"*","Resource":"*",
 "Condition":{"StringNotEquals":{"aws:RequestedRegion":"ap-south-1"}}}
```

```
Error: error configuring Terraform AWS Provider:
  AWS account ID not found for provider.
  error calling sts:GetCallerIdentity: AccessDenied
```

**The error never mentions regions** — so you'd debug IAM policies for an hour.

**The correct pattern: a positive list of regional services.**

| Approach | Global services | Verdict |
|---|---|---|
| Blanket deny `*` | ❌ broken | never |
| Blanket deny + `NotAction` list | ✅ works | ok, but the exempt list is easy to get wrong |
| **Deny a positive list of regional services** | ✅ untouched | **chosen** |

**The positive list can't break authentication**, because `sts`, `iam`, `s3`, `ce`, `budgets` are not in it. **It still catches the real mistake** — `terraform apply` in the wrong region creating a bill.

### How the condition works

```json
"Condition": { "StringNotEquals": { "aws:RequestedRegion": "ap-south-1" } }
```

**`aws:RequestedRegion` is a GLOBAL condition key** — no service prefix, so one statement covers all 16 services:

| Kind | Example |
|---|---|
| **Global** | **`aws:RequestedRegion`**, `aws:SourceIp`, `aws:MultiFactorAuthPresent`, `aws:PrincipalArn` |
| Service-specific | `s3:x-amz-server-side-encryption`, `ec2:InstanceType` |

**`StringNotEquals` semantics:**

```
ap-south-1   → NOT unequal → deny does not apply ✅
us-east-1    → unequal      → DENIED ✅
key absent   → "not equals" TRUE → DENIED
```

**That third row is the danger** — and precisely why `iam`/`sts`/`s3` are excluded from the Action list.

### Two bugs caught before attaching

**Bug 1 — `iam:UpdateAssumeRolePolicy` was in the global deny**

Terraform calls it whenever a role's **trust policy** changes:

```
Error: updating IAM Role (portfolio-ecs-task-execution):
  AccessDenied: not authorized to perform: iam:UpdateAssumeRolePolicy
```

**Moved to the portfolio-scoped allow.** **Deny always beats allow**, so the global deny would have won regardless of a later allow statement.

**Bug 2 — `Deny s3:PutObject` with an encryption condition would have broken `terraform init`**

```json
{"Effect":"Deny","Action":"s3:PutObject",
 "Condition":{"StringNotEquals":{"s3:x-amz-server-side-encryption":"AES256"}}}
```

**Terraform's S3 backend does not send that header** — it relies on bucket default encryption. Every state write would be denied.

**Lesson: a `Deny` with a `StringNotEquals` condition assumes the client sends the header. Most tools don't.** Enforce encryption with **bucket default encryption + a bucket policy**, not an identity-policy deny.

### Verification

```bash
# out of region — should be denied
aws ec2 describe-vpcs --region us-east-1 --profile portfolio
```

```
UnauthorizedOperation: User arn:aws:iam::977099009814:user/Athena is not authorized
to perform: ec2:DescribeVpcs with an explicit deny in an identity-based policy:
arn:aws:iam::977099009814:policy/portfolio-write
```

```bash
aws sts get-caller-identity --profile portfolio     # ✅ Identity works — Terraform can auth
aws iam get-user --profile portfolio                # ✅ global service unaffected
aws s3 ls --profile portfolio                       # ✅ global namespace works
aws ec2 describe-vpcs --region ap-south-1 --profile portfolio --query "length(Vpcs)"   # → 1
```

**All four passed.** The `sts` check is the one that proves the region deny is correctly scoped.

### IAM error taxonomy — the difference that matters

| Message | Meaning |
|---|---|
| **"because no identity-based policy allows …"** | **implicit deny** — nothing granted it |
| **"with an explicit deny in an identity-based policy: arn:…"** | **explicit deny** — something actively forbids it, and it names the policy |

**An explicit deny cannot be overridden by any allow, including an admin policy.** It is the strongest state in IAM.

---

## Part 3 — the first real write

### The S3 state bucket

```cmd
aws s3api create-bucket --bucket portfolio-tfstate-977099009814 --region ap-south-1 --create-bucket-configuration LocationConstraint=ap-south-1 --profile portfolio
```

```json
{
    "Location": "/portfolio-tfstate-977099009814",
    "BucketArn": "arn:aws:s3:::portfolio-tfstate-977099009814"
}
```

**First successful write.** The `Location` field — not `AccessDenied` — is the proof the policy works.

**Note the `LocationConstraint`:** `us-east-1` needs none; **every other region does**, or you get `IllegalLocationConstraintException` (learned on Day 8, still true).

**Opening the bucket URL in a browser returns `AccessDenied` — that is correct**, not a bug. The bucket is private.

### AWS applied two of the three lockdowns itself

| Setting | Status | Why |
|---|---|---|
| **Public access block** — all 4 flags | ✅ already `true` | **AWS default since April 2023** |
| **Default encryption** — SSE-S3 AES256 | ✅ already on | **AWS default since January 2023** |
| **Versioning** | ❌ empty | **not a default — must be enabled** |

```cmd
aws s3api put-bucket-versioning --bucket portfolio-tfstate-977099009814 --versioning-configuration Status=Enabled --profile portfolio
```
```json
{ "Status": "Enabled" }
```

**Why versioning specifically matters for state:**

> **State corruption is recoverable only if an older version exists.** Without versioning, a bad `apply` that writes a broken `terraform.tfstate` is unrecoverable — and the state is the only record of what exists.

---

## Part 4 — teardown checklist

`docs/iam-teardown-checklist.md` written. Key content:

| Section | Detail |
|---|---|
| **Before destroying** | `terraform state list`, `terraform plan -destroy` |
| **Dependency order** | 18 steps — a VPC can't be deleted while a NAT or ENI is attached |
| **What `destroy` does NOT remove** | ECR images · EIPs · NAT · log groups · RDS snapshots · DynamoDB · IAM policy attachments |
| **9-command zero sweep** | every check returns `0` when clean |
| **Cost traps ranked** | NAT $33/mo → ALB $18 → RDS $15 → EIP $3.60 → log groups forever |
| **Stuck-resource fixes** | `DependencyViolation`, `BucketNotEmpty`, `RepositoryNotEmpty`, IAM-in-use |
| **Tag safety net** | `resourcegroupstaggingapi` lists everything tagged `Project=portfolio` |

**The two most expensive silent leaks:**

| Resource | Cost | Why invisible |
|---|---|---|
| **Unassociated Elastic IP** | ~$3.60/mo | NAT creates one; destroying NAT doesn't always release it |
| **Log group with `retention: null`** | grows forever | ECS creates them; Terraform often doesn't track them |

---

## Part 5 — Portfolio Project 2 polish

### A real bug found by actually running the scripts

```
[ OK ] bucket: 2026-12-02 19:37:02 portfolio-tfstate-977099009814
              ↑ the timestamp is inside the bucket name
```

**`aws s3 ls` returns `date time name` — three fields.** The script printed the whole line as the name.

**Fix — no `awk` needed, `read` splits on whitespace:**

```bash
printf '%s\n' "$BUCKETS" | while read -r _ _ bname; do
  [ -n "$bname" ] && ok "bucket: $bname"
done
```

**`read -r _ _ bname`** discards fields 1 and 2 into throwaway `_` variables.

### `--json` on all three scripts

**`health-check.sh`** — one JSON object instead of the report:

```json
{"profile":"portfolio","region":"ap-south-1","account":"<ACCOUNT_ID>","arn":"arn:aws:iam::<ACCOUNT_ID>:user/Athena","warnings":0,"status":"ok"}
```

**Implementation trick — override the output helpers:**

```bash
if [ "$JSON" -eq 1 ]; then
  info() { :; }
  ok()   { :; }
  warn() { WARNINGS=$((WARNINGS + 1)); }   # keep counting
  hdr()  { :; }
fi
```

**The whole script runs unchanged; only the printing is silenced and warnings still count.** No duplicated logic.

```bash
./health-check.sh --json | jq -e '.status == "ok"' || { echo "unhealthy"; exit 1; }
```

**`log-summary.sh`** — needed flag parsing added from scratch, keeping the positional path:

```bash
JSON=0
POSITIONAL=()
while [ $# -gt 0 ]; do
  case "$1" in
    --json)    JSON=1; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    -*)        echo "Unknown option: $1" >&2; exit 2 ;;
    *)         POSITIONAL+=("$1"); shift ;;
  esac
done
[ ${#POSITIONAL[@]} -ne 1 ] && { echo "usage: ..." >&2; exit 2; }
LOGFILE="${POSITIONAL[0]}"
```

**Separating flags from positionals means `--json` works before or after the filename.**

**`log_summary.py`** — replaced manual `sys.argv` counting with `argparse`:

```python
parser.add_argument("logfile", help="path to the log file")
parser.add_argument("--json", action="store_true", help="emit one JSON object")
args = parser.parse_args()
```

**`argparse` exits `2` on bad arguments by default** — which is exactly the documented contract, so the exit codes match the bash version with no extra code.

### Results

```bash
log-summary.sh --json testdata/app.log
{"file":"testdata/app.log","total":7,"error":2,"warn":1,"info":4}

python log_summary.py testdata/app.log --json
{"file": "testdata/app.log", "total": 7, "error": 2, "warn": 1, "info": 4}
```

**Exit codes verified:**

| Case | Exit |
|---|---|
| `log-summary.sh testdata/app.log` | **1** — 2 ERROR lines present |
| `log-summary.sh` (no arg) | **2** |
| `log_summary.py` (no arg) | **2** |
| `log_summary.py missing.log` | **2** |
| `health-check.sh --json \| jq -e .` | **0**, valid JSON |

### Committed samples

```
lab-log/samples/health-check.txt     (account ID redacted)
lab-log/samples/health-check.json
lab-log/samples/log-summary.txt
lab-log/samples/log-summary.json
lab-log/samples/log_summary.json
```

**Account ID redacted to `<ACCOUNT_ID>`** — the repo rule is *"no credentials, keys, tokens, or account-sensitive data are committed."* The bucket name embedded the account ID too (`portfolio-tfstate-<ACCOUNT_ID>`).

### `scripts/aws-cli/README.md`

Written with real output, exit-code tables, the `--json` contract, requirements, and a testing section. **This is the highest-value artefact in the repo** — a reviewer reads it in 90 seconds and never runs the scripts.

---

## `.gitignore` rewritten

The old file was literally `docs/ ` — **with a trailing space**, working only because git trims it.

```
docs/            # private study notes
practice/        # jq scratch files (contain account IDs / OwnerId)
*.tfstate        # Terraform state — never commit
*.tfstate.*
.terraform/
*.tfvars
crash.log
override.tf
*_override.tf
```

**Terraform entries added ahead of session 8.** State contains resource IDs, IPs, and sometimes **plaintext secrets** — an RDS password created by Terraform lands in state.

---

## Scorecard

| Part | Planned | Delivered |
|---|---|---|
| jq | 45 min | ✅ six filters + `-r` + `--arg` + `-e` |
| IAM write policy | 75 min | ✅ **with two bugs caught before attaching** |
| S3 bucket + verification | — | ✅ first write, four checks passed |
| Teardown checklist | — | ✅ `docs/iam-teardown-checklist.md` |
| P2 polish | 60 min | ✅ `--json` ×3, README, samples, **plus a bug fix** |

## Errors and lessons

| # | Issue | Lesson |
|---|---|---|
| 1 | `us`+`id` "both high" (carried from S6) | they sum to 100% — `us` high means `id` low |
| 2 | Pasted console menu text into cmd | **menu navigation ≠ commands** — check the code block |
| 3 | Blanket region deny considered | **breaks `sts`/`iam`/`s3`** → Terraform can't authenticate; use a positive service list |
| 4 | `iam:UpdateAssumeRolePolicy` in global deny | **deny beats allow** — move it to the scoped allow |
| 5 | `Deny s3:PutObject` + encryption condition | **Terraform's backend sends no such header** → use bucket default encryption |
| 6 | `s3 ls` printed the timestamp as the name | `read -r _ _ bname` — no `awk` needed |
| 7 | `git push` hung silently | **GCM `helper-selector` prompt** → `git -c credential.helper= -c credential.helper=store push` |
| 8 | `.gitignore` was `docs/ ` (trailing space) | worked by luck; rewritten properly |

## Five things to drill

1. **`-r` for values, no `-r` for JSON.** The quotes become part of the string and break API calls with `InvalidSubnetID`.
2. **`[...]` makes one document; without it you get a stream.** `jq 'length'` answers two different questions.
3. **A region deny must list services, not `*`** — otherwise `sts:GetCallerIdentity` fails and Terraform can't authenticate at all.
4. **Explicit deny > any allow**, including admin. Read whether the error says "no policy allows" or "explicit deny".
5. **Run the tools.** The `s3 ls` bug had been in `health-check.sh` for weeks and only appeared when the script was executed.

## Interview answers

**"How do you scope an automation user's permissions?"**
> *"Least privilege in layers: allow only what the tool needs, scope IAM actions by resource name pattern so it can't touch my own user, and add a region deny for the regional services so a wrong-region apply fails instead of creating a bill. I keep `sts` and `iam` out of the region deny, because they're global — including them breaks provider authentication entirely. And I verify with a deliberate out-of-region call to confirm the deny fires."*

**"What's the difference between these IAM errors?"**
> *"'No identity-based policy allows' means nothing granted the action — an implicit deny. 'With an explicit deny in an identity-based policy' means something actively forbids it, and no allow can override that. The second is stronger and names the policy, which is why it's the better error to receive."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why does `-r` matter in a script? why must a region deny exclude `sts`? what would you say if asked "how do you give a CI pipeline AWS permissions?")*
