# Day 19 — S11: Docker

**Date:** Wed 9 Dec 2026 · **Session:** S11 (plan session 11 of 37)
**Artefact:** `app/` — a Flask service, containerised

---

## What was built

```
app/
├── main.py           Flask, two routes
├── requirements.txt  flask==3.1.*
├── .dockerignore     excludes secrets, venvs, bytecode
└── Dockerfile        two stages, non-root, health-checked
```

**The service** — 482 bytes of Python:

```python
@app.get("/")
def index():
    return jsonify(service="payments", env=os.getenv("APP_ENV", "dev"),
                   version=os.getenv("APP_VERSION", "0.1.0"))

@app.get("/healthz")
def healthz():
    return "ok", 200

app.run(host="0.0.0.0", port=int(os.getenv("PORT", "8080")))
```

**Three constraints it had to satisfy, because S13 depends on them:**

| Requirement | Why |
|---|---|
| listens on **8080** | `var.app_port = 8080`; the ALB→task SG rule allows only that port |
| exposes **`/healthz`** | the ALB target-group health check polls a path |
| logs to **output streams** | the container filesystem is ephemeral — a file is invisible to every log driver |

**Verified on the host before Docker was involved** — the right order, so any later failure is Docker's, not the code's:

```
$ curl localhost:8080/healthz
ok
$ curl localhost:8080/
{"env":"dev","service":"payments","version":"0.1.0"}
```

---

## The naive Dockerfile — built deliberately, to be measured

```dockerfile
FROM python:3.12
WORKDIR /app
COPY . .
RUN pip install -r requirements.txt
CMD ["python", "main.py"]
```

**Result: 1.14 GB, running as root.**

### Where 1.14 GB actually goes

```
  13.8 MB   RUN pip install -r requirements.txt     ← the dependencies
    890 B   COPY . .                                 ← the application
   68.5 MB   RUN wget python.tar.xz; compile         ← building Python
  ~1.05 GB   the Debian base underneath              ← apt, gcc, headers, docs
 ─────────
   1.14 GB
```

**The application is 890 bytes of a 1.14 GB image — 0.00008%.** Everything else is a build toolchain that never executes at runtime.

### Root, proven rather than assumed

```
$ docker run --rm payments-app:v1 id
uid=0(root) gid=0(root) groups=0(root)
```

Nothing in those five lines named a user, so Docker fell back to root. **In a security review, "runs as root" is a finding** — a container escape that starts as uid 0 has already cleared the first barrier.

---

## The cache problem — measured, not asserted

```dockerfile
COPY . .                          ← everything, including main.py
RUN pip install -r requirements.txt
```

Docker caches each layer keyed on **that instruction and everything before it**. Because `COPY . .` sits above `pip install`, **any change to any file invalidates the dependency layer.**

The experiment:

```
no change made      →   4.5s    (#6 CACHED — everything reused)
one comment added   →  25.9s    (#8 RUN pip install re-ran)
```

**A one-line comment cost 21 seconds and a full dependency download.** In CI that's every commit, on every branch, multiplied by every push.

> **Rule: order layers by how often they change — least often first.**
> `requirements.txt` changes monthly. `main.py` changes hourly.

---

## The fixed Dockerfile

```dockerfile
# ---------- stage 1: build the dependencies ----------
FROM python:3.12-slim AS builder
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install \
      --timeout 120 --retries 5 \
      -r requirements.txt

# ---------- stage 2: runtime ----------
FROM python:3.12-slim
WORKDIR /app
COPY --from=builder /install /usr/local
COPY main.py .

RUN useradd --create-home --uid 10001 appuser
USER appuser

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/healthz').status==200 else 1)"

CMD ["python", "main.py"]
```

### Before / after

| | naive | fixed |
|---|---|---|
| Base | `python:3.12` | `python:3.12-slim` ×2 stages |
| **Size** | **1.14 GB** | **124 MB** — **89% smaller, 9.2×** |
| **User** | `uid=0(root)` | **`uid=10001(appuser)`** |
| Cache | code change → full reinstall | requirements-first → cached |
| Health | none | **`health=healthy`** |
| Layers | 4 | 9 |

### Each fix, and what it buys

| Fix | Effect |
|---|---|
| **two `FROM` lines** | the builder's compiler and pip cache **never reach the final image** |
| **`-slim`** | drops gcc, headers, apt lists — the single biggest saving |
| **`--no-cache-dir`** | pip keeps downloaded wheels by default; dead weight in a layer |
| **`--prefix=/install` + `COPY --from`** | copies *only* site-packages across the stage boundary |
| **`USER appuser`** | no more uid 0 — proven with `id` |
| **`HEALTHCHECK` via `python -c`** | **`slim` has no `curl`** — so the check uses the stdlib, adding nothing to the image |
| **`COPY main.py .`** not `COPY . .` | explicit, minimal layer; unrelated files can't bust the cache |

### Verified

```
$ docker images payments-app:v3
v3   124MB

$ docker run --rm payments-app:v3 id
uid=10001(appuser) gid=10001(appuser) groups=10001(appuser)

$ docker run -d -p 8082:8080 payments-app:v3
$ curl localhost:8082/healthz
ok
$ docker inspect --format '{{.State.Health.Status}}' t4
healthy

$ docker ps
t4  payments-app:v3  Up 49 seconds (healthy)  0.0.0.0:8082->8080/tcp
```

**Logs reach the stream, which is what `awslogs` will read in S13:**

```
2026-12-09 16:36:32 INFO 172.17.0.1 - - "GET /healthz HTTP/1.1" 200 -
```

---

## Immutable tags — a tag is a pointer, not a version

Rebuilding with the **same** tag:

```
build 1  →  ID e559d7279e7c
build 2  →  ID 036ac69e22f3      ← both called :v3
```

**The tag moved. The first image became dangling.** Nothing warned.

**Why that breaks production:** a task definition pins `image: payments-app:v3`. You tested `e559d…`. At 3am a task restarts and pulls `036ac…` — **different code, same label, no alert.** And "which code is running?" has no answer.

**`latest` is not special.** `docker build -t app .` applies it implicitly; `docker pull app` fetches it. It means *"whatever was pushed as latest most recently"*, not *"newest"*.

### Three defences

| Approach | How | Strength |
|---|---|---|
| **Unique tag** | `app:abc1234` from the git SHA | traceable to a commit |
| **Tag immutability** | ECR repo setting `IMMUTABLE` — same tag rejected | strong |
| **Digest pinning** | `image: …@sha256:036ac…` | strongest — content-addressed |

**`docker inspect` showed no `RepoDigest`** — digests only exist once an image is in a registry. **That is S12's job.**

---

## Two environment problems hit on the way

### 1. `Notepad` saved `Dockerfile.txt`

```
ERROR: failed to solve: failed to read dockerfile: … no such file or directory
```

**Notepad's Save dialog defaults to "Text Documents (*.txt)"** — typing `Dockerfile` yields `Dockerfile.txt`. Docker looks for a file named exactly `Dockerfile`.

**Fix:** set the type dropdown to **All Files (*.*)** before saving, or quote the name.

### 2. `pip` timed out to PyPI *inside the container*

```
ReadTimeoutError: HTTPSConnectionPool(host='files.pythonhosted.org',
port=443): Read timed out.
```

The host had no trouble; the container's network did. **Fixed with `--timeout 120 --retries 5`** — which belongs in any Dockerfile that installs packages, not just this one.

### 3. `python` in cmd was an embeddable distribution

```
C:\Users\Imvin\python-3.12.0-embed-amd64\python.exe: No module named pip
```

**An embeddable Python ships without `pip`, `venv`, or `import site`** — it exists to be bundled inside other applications. It was winning on PATH ahead of a real Python 3.14.

```cmd
python  →  embeddable 3.12, no pip    ✗
py      →  real 3.14.7, pip 26.2.1    ✓
```

**`py` is the Windows Python Launcher** — it ignores PATH and picks the *registered* installation. Same class of bug as the Terraform PATH shadowing: **an earlier PATH entry beating a better one.** The reflex that resolves both is `where <command>`.

---

## Interview answers this session earns

**"Why multi-stage?"**
> *"Because the thing that builds your dependencies isn't the thing that runs them. Stage one has pip and a compiler; stage two ships only the installed packages. Without the split, every compiler, header and wheel cache in the builder ends up in production — 1.14 GB against 124 MB here, and the larger image is also a larger attack surface."*

**"How do you keep Docker builds fast?"**
> *"Order layers by change frequency. Requirements first, code last. I measured it: a one-line change to the app took the build from 4.5 seconds to 25.9, because `COPY . .` sat above `pip install` and invalidated the dependency layer. In CI that's every commit."*

**"Why does a non-root user matter if the container is already isolated?"**
> *"Because isolation fails sometimes. If it does, the process's UID is the next barrier — and by default a container runs as uid 0. Setting USER means an escape starts unprivileged. It's one line, and it's a standing finding in a security review if it's missing."*

**"Why not deploy `latest`?"**
> *"Because a tag is a mutable pointer. I proved it — two builds, same tag, different image IDs. A task restart can pull code you never tested, and there's no record of what changed. Tag with the commit SHA, make the registry reject overwrites, and pin the digest where you can."*

**"How does the app's health check work?"**
> *"`HEALTHCHECK` runs a Python one-liner that requests `/healthz` and exits non-zero if it isn't 200 — Python rather than curl, because `slim` doesn't ship curl and the check shouldn't add a package to the image. Worth noting ECS largely ignores the image's health check and uses the ALB target group instead; the image one is what makes `docker ps` say healthy."*

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why is `0.0.0.0` different from `127.0.0.1` inside a container? what surprised you about where the 1.14 GB went? which of the three environment bugs would have cost you most in a real job, and why?)*
