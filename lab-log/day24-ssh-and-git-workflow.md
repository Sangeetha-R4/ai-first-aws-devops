# Day 24 — SSH access: a runbook, proved by its failures

**Date:** Sat 26 – Sun 27 Dec 2026
**Session:** GAP-1 + GAP-2 — the SSH access artefact, and the repo's first real pull request
**Artefact:** this runbook + captured output, delivered through a reviewed PR

---

## Why this exists

Two "show me" questions had no evidence behind them:

- **"Walk me through SSH access."** — the Day 7 `sshlab` container was dead, and the evidence with it. The container was still sitting there, `Exited (137)` from eight weeks earlier.
- **"Show me how you work in Git."** — the repo had branches but **zero pull requests.** Nothing had ever been reviewed.

**So this is one exercise with two outputs:** a runbook written the way an on-call document is written, and the fact that it reached the repo through a pull request rather than a push to `main`.

---

## Part 1 — the runbook

### Scope

**Access to a Linux host by SSH using key authentication.** One host, one user, one port. **Not** covered: bastion hosts, session recording, certificate authorities, or SSH through a load balancer.

### Prerequisites

| | |
|---|---|
| an SSH client | `ssh -V` → the host has OpenSSH; Windows ships it |
| a keypair | `ssh-keygen -t ed25519 -f ~/.ssh/<name> -N ""` — **on the *client*, never on the server** |
| the public half on the server | as a line in `~/.ssh/authorized_keys` |
| `sshd` running | `pgrep -a sshd` → `/usr/sbin/sshd [listener]` |
| the port reachable | from the client: `Connection refused` means it is not |

### The rule that decides success

> **`sshd` will not use a key file that anyone other than its owner can *write*.**

```
~/.ssh                    700   drwx------
~/.ssh/authorized_keys    600   -rw-------
owned by the target user
```

**Readable by others is fine. Writable by others is refused** — and the client is told only `Permission denied (publickey)`, which points at the key, not at the permissions. **This is the single most misleading failure in SSH**, and it is why the verification step below exists.

### Procedure

**1 — generate the keypair on the client**

```bash
ssh-keygen -t ed25519 -f ~/.ssh/sshlab_ed25519 -N "" -C "sshlab"
```

- **named explicitly** — never overwrite a personal `id_ed25519`
- **`-N ""`** — no passphrase, **lab only**; production wants a passphrase plus `ssh-agent`
- **`-C`** — a comment on the public key, so you can tell keys apart on the server

**2 — place the public key on the server**

```bash
mkdir -p ~/.ssh
cat sshlab_ed25519.pub >> ~/.ssh/authorized_keys
chmod 700 ~/.ssh
chmod 600 ~/.ssh/authorized_keys
```

**Verify immediately, before trying to log in:**

```bash
ls -ld ~/.ssh ~/.ssh/authorized_keys
wc -c ~/.ssh/authorized_keys
```

**Expected `drwx------`, `-rw-------`, and a byte count matching the `.pub` file.** **If the file is 0 bytes, the copy failed and no amount of retrying `ssh` will help.**

**3 — confirm the daemon and the port**

```bash
pgrep -a sshd                 # server side
ss -tlnp | grep :22           # is anything listening, and on what
```

**In a container there is no `systemd`**, so `sshd` is started directly and the privilege-separation directory must be created first:

```bash
mkdir -p /run/sshd && /usr/sbin/sshd
```

**Without it: `Missing privilege separation directory: /run/sshd`.**

**4 — connect**

```bash
ssh -i ~/.ssh/sshlab_ed25519 -p 2222 -o StrictHostKeyChecking=accept-new root@<host>
```

**`-i` names the private key; `-p` when the port isn't 22; `accept-new` records the host key on first contact and refuses if it changes later.** **A changed host key is not a nuisance to be silenced with `-o StrictHostKeyChecking=no` — it is either a rebuild or an interception.**

### Verification — what "it worked" actually looks like

```bash
ssh -i ~/.ssh/sshlab_ed25519 -p 2222 root@127.0.0.1 "hostname; whoami; id; uname -sr; uptime"
```

```
61120afab91a
root
uid=0(root) gid=0(root) groups=0(root)
Linux 5.10.16.3-microsoft-standard-WSL2
 19:28:49 up 55 min,  0 user,  load average: 0.00, 0.00, 0.00
```

**Two things worth reading in that output:**

- **`uname -sr` reports the *host* kernel** — `microsoft-standard-WSL2`, not an Ubuntu kernel. **A container is not a virtual machine; it shares the host kernel.** **Reading that line as "wrong kernel" is a category error.**
- **`whoami` vs `id`** — `whoami` gives the name, `id` gives the uid, the gid and the groups. **On a box with `nsswitch` pointing at LDAP or AD they can disagree**, which is why `id` is the one to paste into a ticket.

### Failure modes — captured, not imagined

| symptom (client) | cause | fix |
|---|---|---|
| **`Permission denied (publickey,password).`** | **`~/.ssh` or `authorized_keys` is writable by group/other** (777 / 666) | `chmod 700 ~/.ssh; chmod 600 ~/.ssh/authorized_keys` |
| **`Permission denied (publickey).`** | public key absent, wrong key, or `authorized_keys` is 0 bytes | `wc -c` the file; check you copied the `.pub`, not the private key |
| **`Permission denied (publickey,password).`** with a passphrase-protected key | `ssh-agent` not loaded | `ssh-add ~/.ssh/<key>` |
| **`ssh: connect to host … port 2223: Connection refused`** | **nothing is listening on that port** — wrong port, or the container's port isn't published | check `-p host:container`; `ss -tlnp` on the server |
| **`Connection closed by 127.0.0.1 port 2222`** | **the port is published but nothing inside is listening** — `sshd` is down | `pgrep -a sshd`; restart `sshd` |
| `Host key verification failed` | the host key changed | **investigate before removing the `known_hosts` line** |
| `Missing privilege separation directory: /run/sshd` | no `systemd` in a container | `mkdir -p /run/sshd` |

> **`Connection refused` and `Connection closed` are the two most useful words in this table.** **Refused = nothing on the host port at all. Closed = something accepted the TCP connection and then hung up — so the path is fine and the daemon is not.**

### Teardown

```bash
docker rm -f sshlab            # the name is held until the container is removed, even when it's dead
rm ~/.ssh/sshlab_ed25519*      # lab key; production keys belong in an agent, not on disk in a home directory
```

---

## Part 2 — what the failures taught, and one correction

**This runbook was written against a live host, and the first version of its failure table was wrong.**

**I had asserted that `chmod 644` on `authorized_keys` breaks key authentication. Tested:**

```
authorized_keys 644 (world-readable)   →  uid=0(root)  …  it works
authorized_keys 666 (world-writable)   →  Permission denied (publickey,password).
~/.ssh 777        (world-writable dir) →  Permission denied (publickey,password).
```

**`sshd`'s `StrictModes` rejects what others can *write*, not what others can *read*.** **The rule is about the host's integrity — nobody else may be able to add a key — not about secrecy of the public key, which is public by design.**

**Recorded because the difference between "my notes said" and "I ran it" is the whole point of a lab log.**

---

## Part 3 — the Git workflow this arrived through

**The repo had branches but no pull requests.** **This change is the first one that went through review.**

> **This PR: [#1](https://github.com/Sangeetha-R4/ai-first-aws-devops/pull/1)** — base `rebuild/terraform`, one file, **+201 / −0**, reviewed before merge.

```
1  branch      git switch -c ssh-access-evidence
2  change      the runbook, written from captured output
3  commit      one commit, message says what and why
4  push        git push -u origin ssh-access-evidence
5  open        gh pr create --base <branch> --title … --body …
6  review      gh pr diff            ← read your own diff before anyone else does
7  merge       gh pr merge --merge
```

**Why a PR for a document:** **the diff is reviewable, the conversation is attached to the change, and `git log` on the target branch records that someone other than the author looked at it** — **which is what "show me how you work in Git" is actually asking.**

**The commands that make it reviewable rather than ceremonial:**

```bash
gh pr diff 12                  # the exact change, as a reviewer sees it
gh pr checks 12                # any CI attached to the branch
gh pr view 12 --json files     # what it touches
gh pr merge 12 --merge         # merge, not squash — keep the commit history
```

---

## Numbers

```
key            ed25519, 399 B private / 89 B public
container      ubuntu:24.04, -p 2222:22, hostname 61120afab91a
kernel         Linux 5.10.16.3-microsoft-standard-WSL2   ← the HOST kernel
failure modes  3 reproduced, 1 of my own claims disproved
```

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: what does `StrictModes` actually protect, and why is the client's error message so unhelpful? What would you check first if a colleague said "SSH stopped working"? And what did opening this PR change about how the change felt compared with pushing straight to a branch?)*
