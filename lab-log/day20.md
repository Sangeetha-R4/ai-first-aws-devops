# Day 20 — S12: ECR

**Date:** Wed 16 Dec 2026 · **Session:** S12 (plan session 12 of 37)
**Artefact:** a private ECR repository holding one immutable, scanned image · `ecr/lifecycle.json`

---

## What was built

```
registry    977099009814.dkr.ecr.ap-south-1.amazonaws.com
            └── repository  payments-app        IMMUTABLE · scanOnPush · AES256
                └── tag     3dd3a6c             ← the commit this image came from
                    └── digest sha256:c2669287e4697bc1a53e3df2e9065e1fcc00bd29e9fc4541686432053ca3a0a4
```

| Setting | Value | Why |
|---|---|---|
| tag mutability | **IMMUTABLE** | a tag must never point at different code |
| scan on push | **true** | automatic, or nobody runs it |
| encryption | **AES256** (default) | every ECR repo is encrypted at rest; the question is *which key* |
| visibility | **private** | `arn:aws:iam::<account-id>:repository/payments-app` |

**The tag is the commit SHA, not `v1` or `v3`.** A counter says nothing about which code is inside, and under immutability a counter can only ever be used once — so the two settings fight each other. `git rev-parse --short HEAD` → `3dd3a6c` costs nothing and is unique forever.

---

## Registry ≠ repository

The confusion worth writing down, because the words collide with GitHub:

```
REGISTRY     <account>.dkr.ecr.<region>.amazonaws.com   one per account+region — exists already
REPOSITORY   .../payments-app                           a named shelf for one app's images — you create it
IMAGE        sha256:c266…                               the artefact
TAG          3dd3a6c                                    a label you choose
```

| | GitHub repo | ECR repository |
|---|---|---|
| holds | commits, branches, files | image layers + manifest |
| versioned by | commit SHA | tag, identified by digest |
| accessed with | `git clone` / `push` | `docker pull` / `push` |

**The GitHub repo is where the Dockerfile lives. The ECR repository is where the built image lives.** One is the recipe, the other is the cake.

---

## Create

```cmd
aws ecr create-repository --repository-name payments-app --image-tag-mutability IMMUTABLE ^
  --image-scanning-configuration scanOnPush=true --region ap-south-1 --profile portfolio
```

```json
"repositoryUri": "977099009814.dkr.ecr.ap-south-1.amazonaws.com/payments-app",
"createdAt": "2026-12-16T19:15:16.901000+05:30",
"imageTagMutability": "IMMUTABLE",
"imageScanningConfiguration": { "scanOnPush": true },
"encryptionConfiguration": { "encryptionType": "AES256" }
```

**Both settings at creation, not afterwards.** Enabling immutability later leaves a window in which a tag could already have been overwritten — and the overwrite is unrecoverable.

**`scanOnPush` is redundant to set as a second call.** `put-image-scanning-configuration` exists, but creating with the flag removes the window where the repository exists and isn't scanning.

---

## Tag and push

```
$ docker images
977099009814.dkr.ecr.ap-south-1.amazonaws.com/payments-app   3dd3a6c   25f6a39dc5bc   124MB
payments-app                                                   v3       25f6a39dc5bc   124MB
```

**Two rows, one IMAGE ID.** `docker tag` copies nothing — it adds a second *name* to an image already stored locally. One of those names happens to be a remote address.

```
$ docker push 977099009814.dkr.ecr.ap-south-1.amazonaws.com/payments-app:3dd3a6c
...
3dd3a6c: digest: sha256:c2669287e4697bc1a53e3df2e9065e1fcc00bd29e9fc4541686432053ca3a0a4 size: 1992
```

**Verified from the registry, not from the push output:**

```json
"tags": ["3dd3a6c"],
"digest": "sha256:c2669287e4697bc1a53e3df2e9065e1fcc00bd29e9fc4541686432053ca3a0a4",
"pushed": "2026-12-16T19:44:00.495000+05:30"
```

**Three identifiers, all different, all useful:**

| | Value | Origin |
|---|---|---|
| tag | `3dd3a6c` | chosen by me |
| image ID | `25f6a39dc5bc` | local, hash of the image config |
| **digest** | `sha256:c266…` | **computed by the registry at push time** |

**The tag is a promise; the digest is a fact.** A tag can be re-pointed (blocked here), a digest cannot lie.

**Registry size ≠ local size:**

```
docker images                    124 MB      ← uncompressed, on disk
imageSizeInBytes            45,885,639 B     ← 43.8 MB, layers stored gzipped
```

ECR bills the second number.

---

## Scan findings — 37, and none of them are mine

```
CRITICAL  0
HIGH     17
MEDIUM   11
LOW       3
UNDEFINED 6
```

| CVE | Package | Version | CVSS |
|---|---|---|---|
| CVE-2026-95692 | openssl | `3.5.9-1~deb13u1` | 7.5 |
| CVE-2026-78410 | util-linux | `2.41.5-0+deb13u1` | 7.8 |

**The policy was written down *before* looking at the results** — otherwise you rationalise whatever comes back:

> Gate: no CRITICAL finding with an available fix. Everything else recorded and accepted with a reason.

**Gate passes: zero CRITICAL.**

### These are base-image debt

```
$ docker history payments-app:v3
CMD ["python" "main.py"]              ← mine
USER appuser                          ← mine
COPY main.py .                        ← mine
COPY /install /usr/local              ← mine
──────────────────────────────────────
RUN set -eux; savedAptMark="$(a…      ← Debian's, inside python:3.12-slim
ENV PYTHON_SHA256=b5796915dc…         ← Debian's
```

```
$ dpkg -l | grep -c '^ii'
87
$ dpkg -l openssl util-linux libssl3t64
ii  libssl3t64:amd64  3.5.9-1~deb13u1
ii  openssl           3.5.9-1~deb13u1     ← CVE-2026-95692
ii  util-linux        2.41.5-0+deb13u1    ← CVE-2026-78410
```

**Eighty-seven OS packages inherited from `FROM python:3.12-slim`**, at exactly the versions the scanner flagged. The scanner reads `dpkg`'s database and cannot tell which layer a package came from — and it doesn't care, because I ship it either way.

| Property of debt | |
|---|---|
| not introduced by me | the base did |
| not fixable in my code | there is no line to change |
| still mine | it's in the image I deploy |
| **grows** | new CVEs are published for packages that never changed |

**Serviced by a refresh cadence, not by chasing individual CVEs:**

```
docker pull python:3.12-slim          ← same tag, rebuilt upstream
FROM python:3.12-slim@sha256:...      ← pin, so moving is a decision not a drift
```

### The limitation nobody mentions

**ECR basic scanning reads OS packages only — `dpkg`, `rpm`, `apk`.**

```
dpkg packages   → scanned ✅   (where all 37 findings came from)
pip packages    → INVISIBLE ❌ (Flask, Werkzeug, Jinja2 — zero findings ≠ zero risk)
```

**Amazon Inspector (enhanced scanning) is what covers language packages**, continuously, for a cost. `scanOnPush` says nothing about my Flask version and no output anywhere tells you that.

---

## Proving immutability — the first attempt proved nothing

**Push #2, same tag, same image:**

```
3dd3a6c: digest: sha256:c2669287e4697bc1a53e3df2e9065e1fcc00bd29e9fc4541686432053ca3a0a4
```

**Accepted.** Because the manifest was byte-identical — there was nothing to overwrite. `IMMUTABLE` means *"this tag may never point at different content"*, not *"this tag may never be pushed twice."*

**So the test was incapable of failing.** The correct test needs different content under the same tag: one comment added to `main.py`, rebuilt, retagged, pushed.

```
$ docker push 977099009814.dkr.ecr.ap-south-1.amazonaws.com/payments-app:3dd3a6c
ada28a1ce489: Pushed
fb75a05521f3: Pushed
8c01f3d78770: Layer already exists
...
tag invalid: The image tag '3dd3a6c' already exists in the 'payments-app'
repository and cannot be overwritten because the tag is immutable.
```

**That rejection is the requirement.** And the registry was verified intact afterwards:

```
images in repo   1
tag              3dd3a6c
digest           sha256:c266…     ← unchanged
```

The two uploaded layers are **unreferenced blobs** — no image record — so a lifecycle rule on `untagged` images does *not* target them. ECR garbage-collects unreferenced layers on its own schedule.

---

## Lifecycle policy — `countUnit` is required, and the docs say it isn't

```json
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Expire untagged images older than 14 days",
      "selection": {
        "tagStatus": "untagged",
        "countType": "sinceImagePushed",
        "countUnit": "days",
        "countNumber": 14
      },
      "action": { "type": "expire" }
    }
  ]
}
```

**Without `"countUnit": "days"` the API rejects it:**

```
InvalidParameterException: Invalid parameter at 'LifecyclePolicyText' failed to satisfy
constraint: 'Lifecycle policy validation failure: instance failed to match exactly one
schema (matched 0 out of 4)'
```

**The JSON was syntactically valid — `py -m json.tool` parsed it — and still failed**, because `countUnit` is mandatory alongside `sinceImagePushed` even though AWS documents it as deprecated and optional.

Four shapes tested against the API:

```
untagged + sinceImagePushed                 → rejected
untagged + sinceImagePushed + countUnit     → ACCEPTED
untagged + imageCountMoreThan               → accepted, but means "keep 14 newest images"
any      + sinceImagePushed                 → rejected
tagged   + sinceImagePushed + tagPrefixList → rejected
```

**`countType` has two meanings and only one expresses days:**

| value | means |
|---|---|
| `imageCountMoreThan` | keep the newest N **images** |
| `sinceImagePushed` | older than N **days** ← what the ticket asked for |

**Then proved it selects the right images without deleting anything:**

```json
"status": "COMPLETE",
"summary": { "expiringImageTotalCount": 0 }
```

**Zero — because the only image is tagged, and the rule matches untagged.** If that number were 1, the rule would be queued to delete the only artefact in the registry.

---

## What went wrong

### 1. `docker build` ran from the wrong directory

```
ERROR: failed to solve: failed to read dockerfile: open
/var/lib/docker/tmp/buildkit-mount2414017480/Dockerfile: no such file or directory
```

**The path in that error is BuildKit's internal mount — it is not a real path to inspect.** It means "no `Dockerfile` in the build context."

```
=> => transferring dockerfile: 2B        ← the tell
=> => transferring context: 2B
```

**Two bytes transferred = an empty context.** The command had run from the repo root, not `app/`.

```cmd
cd                                  ← prints the current directory in cmd
cd C:\Users\Imvin\ai-first-aws-devops\app
docker build -t payments-app:immut .
```

**Or without changing directory**, because `-f` and the context are two separate things:

```cmd
docker build -f app/Dockerfile -t payments-app:immut app
```

### 2. `docker tag` with two silent errors

```
docker tag payments-app  977099009814.dkr.ecr.ap-south-1.amazonaws.compayments-app:3dd3a6c
                ↑                                                          ↑
           no :v3 → means :latest                          missing / between registry and repo
```

**`No such image: payments-app:latest`** sounds like the image was deleted. It wasn't — I asked for the wrong name. **Docker assumes `:latest` when the tag is omitted.**

### 3. `describe-images` returns `imageScanStatus: null`

```json
{ "status": null, "summary": null }        ← with an explicit --image-ids
```

**While the findings endpoint says the scan completed:**

```json
"status": { "status": "COMPLETE" },
"counts": { "HIGH": 17, "MEDIUM": 11, "LOW": 3, "UNDEFINED": 6 }
```

**The summary fields on `describe-images` were not populated; `describe-image-scan-findings` is the authoritative endpoint.** A `null` there is not a failed scan — verify at the endpoint that actually holds the answer.

### 4. A valid JSON that AWS rejected

Covered above: syntactically perfect, schema-invalid, because of one missing field the documentation calls optional. **`py -m json.tool` proves it parses. It does not prove AWS will accept it.**

---

## Credential scan — the last requirement, and it found two things

**Swept the whole history, not just the current tree:**

```
AKIA / ASIA key patterns                     0
-----BEGIN … PRIVATE KEY-----                0
aws_access_key_id / aws_secret_access_key    0 commits
ghp_ (GitHub) / xoxb- (Slack)                0
.env / .pem / .key / id_rsa committed        0
```

**One `password =` hit — a teaching example, not a leak:**

```
lab-log/day10.md:430   password = "hunter2"   # 🔴 now in terraform.tfstate, plaintext, forever
```

### Finding 1 — the account ID was never redacted

`README.md` claimed *"Account IDs are redacted to `<account>` in all committed output."* **It was false: 9 files, 31 occurrences, in the current tree** — inside ARNs and in the state bucket name (`portfolio-tfstate-<account-id>`), including three live Terraform configs.

**Decision: fix the claim, not the history.** Scrubbing with `git filter-repo` would rewrite ~9 commits and force-push, and `lab-log/` would stop being captured output — which is its only value. **An account ID is an identifier, not a credential; it appears in every permission error.** The README now says so.

### Finding 2 — `docs/` was committed before it was gitignored

```
1a219bb  Day 1-2: Linux fundamentals and networking evidence
1ad4ff8  Ignore docs folder; keep study notes local…
```

Three files: `docs/current-state.md`, `docs/day1-commands-reference.md`, `docs/day2-networking-reference.md`. **Checked: no account ID, no keys, no passwords at those commits.**

**The lesson: `.gitignore` stops future tracking. It does not untrack, and it never rewrites history.**

```
git log --all -- docs/                    ← still lists those commits
git show 1a219bb:docs/current-state.md    ← still prints the file
```

---

## Interview answers this session earns

**"Why not tag with `latest`?"**
> *"Because a tag is a mutable pointer and `latest` doesn't even tell you what it points at. I tag with the commit SHA, make the repository reject overwrites, and pin the digest in the task definition where I can. Then the running container can be traced back to a commit, and a rebuild can't silently replace it."*

**"What does immutability actually buy you?"**
> *"It stops a tag pointing at different content. I tested it wrong the first time — re-pushed the same image and it was accepted, because nothing was being overwritten. The real test is different content under the same tag, and then the registry refuses the manifest. The digest proved nothing slipped through afterwards."*

**"What does your vulnerability scan actually cover?"**
> *"OS packages only — `dpkg`, `rpm`, `apk`. It found 17 HIGH in openssl and util-linux from the `python:3.12-slim` base, and it says nothing about my Python dependencies at all. For those I'd need Amazon Inspector. That distinction matters because 'we scan on push' sounds like full coverage and isn't."*

**"What do you do with 17 HIGH findings?"**
> *"Record them, state the gate, and service them by refreshing the base image on a cadence — not by chasing Debian CVEs one at a time. All 17 come from packages I never installed, at versions my base pins. The fix is a newer base, or a different base entirely."*

**"Why a private registry?"**
> *"Nobody outside the account can pull. Anonymous requests get 401; there's no repository policy, so there are no cross-account grants either. A repository policy is how you'd deliberately open it to a customer's CI — and you don't add one until something needs it."*

---

## Numbers from this session

| | |
|---|---|
| repository | 1 private, `payments-app` |
| images | 1, tag `3dd3a6c`, immutable |
| digest | `sha256:c2669287e4697bc1a53e3df2e9065e1fcc00bd29e9fc4541686432053ca3a0a4` |
| registry size | 43.8 MB (124 MB uncompressed) |
| scan | 37 findings · **0 CRITICAL** · 17 HIGH · 11 MEDIUM · 3 LOW · 6 UNDEFINED |
| OS packages inherited | 87 |
| immutability | proven by rejection, registry verified unchanged |
| lifecycle preview | 0 images expiring |
| credentials in history | none |

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why does the digest matter when you already have a commit SHA? what surprised you about where the 17 HIGHs came from? which of the four things that went wrong tonight would have cost you most in a real job?)*
