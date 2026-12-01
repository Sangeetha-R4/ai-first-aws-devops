# Day 14 — Linux Troubleshooting (7 blocks + 3 blind scenarios)

**Dates:** 2026-11-27 → 2026-12-01 (plan session 6)
**Goal:** The two most common ops interview scenarios — *"the server is slow"* and *"the service is unreachable."*
**Environment:** Ubuntu 24.04 container `bfae9c96267f` (`lab1`), 4 vCPU, WSL2 kernel `5.10.16.3-microsoft-standard-WSL2`

---

## The method (not the tools)

Every "it's slow" complaint is one of four resources exhausted, plus one non-resource:

```
CPU · Memory · Disk · Network   +   "the process is stuck"
```

**Check in this order, cheapest first, stop when one is guilty:**

```
1. Load average ÷ cores      → is the box even overloaded?
2. CPU per process           → who's using it?
3. Memory + OOM              → was something killed?
4. Disk SPACE and INODES     → can it write at all?
5. Disk I/O                  → is it waiting on the disk?
6. Connections + limits      → is it accepting work?
7. strace                    → what is the process actually doing?
```

---

## Block 1 — Load average vs CPU count

### The concept

Load average counts **three** things:

```
1. running on CPU                 (R)
2. runnable, waiting for CPU      (R — the run queue)
3. uninterruptible sleep          (D — usually disk I/O)   ← the one people forget
```

**Because of #3, load can be high while the CPU sits idle.**

### The rule

```
load ÷ nproc > 1.0  → saturated
load ÷ nproc > 2.0  → serious
```

| Load | Cores | load/core | Verdict |
|---|---|---|---|
| 6.0 | 8 | 0.75 | fine (75%) |
| 6.0 | **4** | **1.50** | **saturated** |
| 6.0 | 2 | 3.00 | serious |
| 2.0 | 2 | 1.00 | fully loaded |
| 2.0 | 16 | 0.12 | idle |

**`load/core = 2.0` literally means "the average process waits for one full extra process before it starts."** That is the latency users feel.

### Measured result

```
nproc = 4
before:  load 0.04, 0.04, 0.01
spawned 8 burners, +30s:
         load 3.17, 0.80, 0.26       ← only reached a third of the way
vmstat:  r = 8                       ← the truth, immediately
         us = 100, sy = 1, id = 0, wa = 0
```

**8 runnable on 4 cores = 2× oversubscribed. `us` maxed, `wa` zero = CPU-bound.**

### Trap 1 — `vmstat`'s first line is the since-boot average

```
 r   us  id  wa
10    3  96   0   ← average since BOOT. IGNORE.
 8  100   0   0   ← last 1 second
 8   95   0   0   ← last 1 second
```

**`vmstat 1 3` gives two real samples, not three.** Reading `r=10, us=3, id=96` would suggest "CPU is fine" while it was pinned at 100%.

**Rule: skip line 1. Every time. `iostat` does the same thing.**

### Trap 2 — load average lags; `r` is live

**8 runnable processes reported load 3.17** because load average is an exponentially weighted moving average over 1/5/15 minutes.

| Signal | What it is |
|---|---|
| **`vmstat` `r`** | **live truth, right now** |
| load average | a memory of the last minute |

**In an incident, load 3.17 on 4 cores looks survivable. `r=8` says it isn't.**

### Trap 3 — containers read the HOST's load

```
cat /proc/loadavg
1.13 0.78 0.30 1/599 174
                  ↑
        1 runnable / 599 total threads — the whole MACHINE
```

**`/proc/loadavg` is not namespaced.** In Docker/ECS/Kubernetes, `uptime` shows every container plus the host. **A noisy neighbour inflates your reading; your container may be idle.**

### The four columns that decide everything

| Column | Means | Alarm |
|---|---|---|
| **`r`** | runnable **now** | **> nproc** |
| **`b`** | blocked on I/O | > 0 = I/O bound |
| **`us`** | user CPU | high = app working |
| **`wa`** | **waiting on I/O** | high = **disk bottleneck** |

**`us + sy + id + wa + st = 100%`.** They share one budget — `us` and `id` can never both be high.

### The CPU-vs-I/O decision

```
r > nproc  AND  us high  AND  wa ~0   →  CPU-bound  → add CPU / fix the loop
r > nproc  AND  wa high  AND  us low  →  I/O-bound  → adding CPU helps NOTHING
```

### Why `r` can be low while the box is crippled

**I/O-bound processes sit in `b`, not `r`.** A process waiting on a slow disk is **not runnable**.

| Workload | `r` | `b` | `wa` |
|---|---|---|---|
| CPU-bound | **high** | 0 | low |
| **I/O-bound** | **low** | **high** | **high** |

**And load average counts `b` too.** 40 processes stuck on a failing disk = load 40, `r=0`, `b=40`. **Load screams; the run queue says nothing is runnable.**

### Commands

```bash
uptime                 # load 1/5/15
nproc                  # cores
vmstat 1 5             # r, b, wa, si/so — skip line 1
top -b -n1 | head -15  # who
pidstat 1 5            # per-process, container-aware
cat /proc/loadavg      # includes runnable/total threads
```

### Interview answer

> *"Load average against CPU count first — 8 on 4 cores is 2× oversubscribed. Then whether it's CPU or I/O: high `r` and high `us` means CPU-bound, high `wa` means the disk and adding CPU won't help. I trust `vmstat`'s run queue over load average, because load average lags by a minute and in a container it reports the host, not the container."*

---

## Block 2 — Memory and the OOM killer

### Read `free -h` correctly

```
               total   used   free   shared  buff/cache  available
Mem:            15Gi  3.2Gi  8.1Gi    112Mi       4.4Gi       11Gi
```

| Column | Means | Worry? |
|---|---|---|
| `free` | **RAM doing nothing** | **no — wasted RAM** |
| `buff/cache` | page cache (copies of disk data) | **no — droppable** |
| **`available`** | **what a new process can get** | **← the only number** |

**Rule: `free` low + `buff/cache` high = healthy.** The kernel fills idle RAM with cached file data and hands it back instantly when needed.

**Alarm: `available` under ~10% of `total`.**

### Swap — the real signal

| Signal | Meaning |
|---|---|
| `Swap used` | **history** — it swapped at some point |
| **`si` / `so` in `vmstat`** | **swapping RIGHT NOW** |

```
 si   so
  0    0    ← fine
 420  180   ← serious trouble
```

**`si` = swap in (page fault to disk), `so` = swap out.** Swap is ~1000× slower than RAM — on a database, non-zero `si`/`so` is a page-worthy incident.

**`Swap used 1.9Gi` with `si=0, so=0` is not an emergency** — it swapped in the past and the pages now sit unused.

### The OOM killer

**Memory exhausted → the kernel does not crash. It picks a process and kills it.**

```
Out of memory: Killed process 1234 (node) total-vm:2048000kB, anon-rss:1900000kB
```

**It chooses by `oom_score`** — roughly proportional to RAM used.

```bash
cat /proc/self/oom_score
/proc/<pid>/oom_score_adj      # -1000 (never kill) … 0 (default) … +1000 (kill first)
```

| Value | Effect |
|---|---|
| `-1000` | **shield** — kernel avoids this process |
| `+1000` | **sacrifice** — kill this one first |

**Use both: shield what matters, mark what's expendable.** `-1000` is a **priority, not immunity** — if it's the only candidate, it still dies.

**The operational sting: an OOM-killed process leaves NO trace in `top`.** It is simply gone. "The app restarted mysteriously" → look for an OOM kill before a bug.

### Finding an OOM kill

```bash
dmesg | grep -i -E "oom|killed process"
journalctl -k | grep -i oom           # needs systemd
grep -i oom /var/log/syslog
```

### Exit code 137 — TWO families, not one

```
137 = 128 + 9   (killed by SIGKILL)
```

| Cause family | Examples |
|---|---|
| **Memory** | OOM killer · cgroup `memory.max` exceeded · K8s `OOMKilled` |
| **Explicit termination** | `docker kill` · `docker stop` hitting its 10s grace timeout · K8s eviction · ECS task stop · a deploy replacing the task |

**Same exit code, completely different fix.** So the first check is:

```cmd
docker inspect <name> --format "{{.State.ExitCode}} {{.State.OOMKilled}}"
```
```
137 true     ← memory
137 false    ← explicit kill / orchestration
```

### Real example from this lab

```
9c0776d5000e   sshlab   Exited (137) 3 weeks ago
```

**The Day 7 container was SIGKILLed** — not a clean stop (`Exited (0)` would be clean). Cause never confirmed, but `137` is the signature to investigate.

### Containers change which number matters

**`free -h` shows the HOST's memory. The real ceiling is the cgroup.**

```bash
cat /sys/fs/cgroup/memory.max        # hard limit ('max' = unlimited)
cat /sys/fs/cgroup/memory.current    # current usage
```

```
free → available 14Gi     ← the host has room
cgroup → memory.max 512Mi ← you do not
→ OOM-killed at 512Mi with 14Gi "available"
```

**Same class of error as Block 1's host-wide load average.**

| Platform | Where the limit lives |
|---|---|
| Docker | `--memory`, or `/sys/fs/cgroup/memory.max` |
| **ECS** | **`memory` in the task definition** |
| Kubernetes | `resources.limits.memory` |

### Interview answer

> *"I read `available`, not `free` — low `free` with high `buff/cache` is healthy. Non-zero `si`/`so` means active swapping, which is an emergency. For a process that died mysteriously I check exit 137 and `OOMKilled`, then compare `memory.current` to the cgroup `memory.max` — because in a container `free` shows the host and the real ceiling is the cgroup."*

---

## Block 3 — Disk space vs inodes

### Two independent resources

```
df -h /    overlay  251G  8.1G  231G   4%    ← SPACE
df -i /    overlay  16,777,216  153,328  1%  ← INODES (file count)
```

**They fail independently, and the inode one is the classic miss.**

### What an inode is

**Every file and directory consumes one inode** — permissions, owner, size, timestamps, and the block pointers. The **filename is not in the inode**; it's a directory entry pointing at one.

**The inode count is fixed when the filesystem is created.** You cannot add more without reformatting.

### The failure nobody expects

```
$ echo test > /var/log/app.log
-bash: /var/log/app.log: No space left on device

$ df -h /    → 44% used   (53 GB free)
$ df -i /    → 100%        ← THERE IT IS
```

**An empty file consumes an inode but zero data blocks.** So millions of tiny files exhaust inodes with almost no data written.

### Proof — the demo

```bash
mkdir -p /tmp/inode-test && cd /tmp/inode-test
df -i / | tail -1
seq 1 100000 | xargs -I{} touch f{}
df -i / | tail -1
df -h / | tail -1
```

```
before:  IUsed 153,328
after:   IUsed 253,328     ← +100,000 inodes
df -h:   8.1G → 8.1G       ← SPACE UNCHANGED
```

**100,000 files, zero bytes of data.**

### Realistic limits

| Filesystem | Inode allocation | 100 GB disk gets |
|---|---|---|
| **ext4** default | 1 inode per 16 KB | **~6.5 million** |
| ext4 `-T small` | 1 per 4 KB | ~26 million |
| **XFS** | **dynamic** | scales with space — **inode exhaustion effectively impossible** |

**Design answer: XFS is the safer default for a box storing many small files.**

### Finding what's eating inodes

```bash
find / -xdev -type f -printf '%h\n' 2>/dev/null | sort | uniq -c | sort -rn | head -20
```

`-xdev` = stay on one filesystem (don't descend into `/proc`, `/sys`, mounts).

```bash
for d in /*; do printf "%-20s %s\n" "$d" "$(find "$d" -xdev -type f 2>/dev/null | wc -l)"; done | sort -k2 -rn | head
```

**Usual culprits:** session files · per-request log files · mail queue · `/var/lib/docker/overlay2` · `__pycache__` across venvs · `node_modules` · `/var/cache/*`

### `df` vs `du` mismatch

```
df -h /   → 90G used
du -sh /* → 40G total
```

**Two causes only:**

| Cause | Find it |
|---|---|
| **Deleted files still held open** | **`lsof +L1`** |
| **Hidden under a mount point** | bind-mount over it and look, or `du -x` |

**`du` walks the tree; `df` asks the filesystem.** They disagree only when files are invisible to the walk.

### `rm` does not free space if the file is open

**`rm` removes the NAME (directory entry), not the data.**

```
after rm:  (no name)  →  inode 138671  →  blocks still allocated
                         nlink = 0
                         open fds = 1     ← still held
```

**The kernel frees blocks only when `nlink == 0` AND the last fd closes.**

| Action | Frees blocks? | Frees inode? | Process survives? |
|---|---|---|---|
| `rm` (while open) | ❌ | ❌ | ✅ |
| **`truncate -s 0 /proc/PID/fd/N`** | ✅ | ❌ | ✅ **yes** |
| `kill PID` | ✅ | ✅ | ❌ |

**`truncate -s 0 /proc/PID/fd/N` is the incident-response move** — reclaim space with no restart, and the process keeps writing to the same (now empty) fd.

### Fix — delete files, not reformat

```bash
find /var/log/app -type f -mtime +7 -delete
du -sh /var/log/* | sort -rh | head
lsof +L1                          # deleted-but-open
```

**Never reformat for inode exhaustion.** Fix the file proliferation; the filesystem was never the problem.

### The architectural bug

**One file per request is a design defect** — one inode per request, forever, and `ls` in that directory becomes unusable even at 100k files. **Fix = log rotation + central aggregation, not a bigger filesystem.**

### Interview answer

> *"`df -h` shows space, `df -i` shows inodes, and they fail independently. 'No space left on device' with plenty of space free means inode exhaustion — usually millions of tiny files from session storage, per-request logs, or node_modules. I'd find it with `find -printf '%h\n' | sort | uniq -c`, and I'd also check `lsof +L1` for deleted files still held open, because that makes `df` and `du` disagree."*

---

## Block 4 — Disk I/O

### Same first-line trap

```
avg-cpu:  %user  %system  %iowait  %idle
           0.34    0.89     0.08   98.70     ← since boot. IGNORE.
           0.25    1.25     0.00   98.50     ← last 1s
```

**`iostat` line 1 is cumulative history, exactly like `vmstat`.**

### The six columns

| Column | Means | Healthy | Bad |
|---|---|---|---|
| **`%util`** | **% of time the device had I/O in flight** | `< 60%` | **`> 90%` saturated** |
| **`await`** | **ms per request, end to end** | `< 10ms` SSD | **`> 50ms` SSD = trouble** |
| **`aqu-sz`** | average queue depth | `< 1` | **`> 2` per device** |
| `r/s` `w/s` | IOPS | — | context |
| `rkB/s` `wkB/s` | throughput | — | — |
| `rareq-sz` | avg KB per op | — | tiny = inefficient |

### Read `%util` and `await` together

| `%util` | `await` | Diagnosis |
|---|---|---|
| 95% | 200ms | **saturated** — add IOPS |
| **20%** | **200ms** | **slow device** — the disk is bad or throttled |
| 95% | 2ms | busy but healthy — **no headroom though** |

**Low utilisation + high latency = a slow device, not a busy one.** Most people miss this row.

**AWS cause: `gp2` gives 3 IOPS per GB of volume size.** A 100 GB gp2 = 300 baseline IOPS, 3,000 burst. **Burst credits run out → throttled to baseline → `await` explodes while `%util` stays low.** **Fix: gp3 — 3,000 IOPS baseline regardless of size, and cheaper per GB.**

**99% util + 15ms await + 40k IOPS = healthy but zero headroom.** Next 10% of load has nowhere to go — watch `await` for the inflection rather than waiting for an incident.

### Devices in this container

| Device | What |
|---|---|
| `loop0/1/2` | **snap packages** mounted as loopback — ignore |
| `sda` `sdb` | WSL2 virtual disks |
| `sdc` | **Docker overlay backing store** |

### `iotop` does not work in containers

```
Netlink error: No such file or directory (2)
Please enable CONFIG_TASKSTATS...
```

**Docker shares the host kernel but doesn't expose the taskstats netlink interface.** Not installable, not a mistake.

**Substitute: `pidstat -d 1 5`** — per-process `kB_rd/s`, `kB_wr/s`, from `sysstat`, which works fine.

### Measure the disk directly

```bash
dd if=/dev/zero of=/tmp/bigfile bs=1M count=2048 &
iostat -x 2 3
wait && rm -f /tmp/bigfile
```

`dd` prints its own throughput — the direct measurement.

### Interview answer

> *"I read `%util` and `await` together. High `%util` with high `await` means saturated — add IOPS. Low `%util` with high `await` means the device itself is slow, which on AWS often means an EBS volume below its baseline — gp2 at 3 IOPS/GB, fixed by gp3. And I'd attribute it to a process with `pidstat -d`, because `iotop` needs kernel taskstats that containers don't expose."*

---

## Block 5 — Connections, limits, and reachability

### Part A — `ss -tulpn`

| Flag | Means |
|---|---|
| `-t` | TCP |
| `-u` | UDP |
| `-l` | **listening** (not established) |
| `-p` | show process (needs root) |
| `-n` | **numeric — no DNS lookups** |

**Always `-n` in an incident** — reverse-resolving every IP hangs against a broken resolver.

```
tcp LISTEN  0  5  0.0.0.0:8080  0.0.0.0:*  users:(("python3",pid=2659,fd=3))
            ↑  ↑
        Recv-Q Send-Q
```

**`Send-Q = 5` is Python's `listen(5)` default — NOT `somaxconn` (4096).**

> **The kernel enforces `min(app's listen() value, somaxconn)`.** Raising `somaxconn` alone does nothing if the app asks for 5. Check nginx `backlog=`, Java `ServerSocket(port, backlog)`, gunicorn `--backlog`.

**`Recv-Q` on a LISTENING socket = live backlog depth:**

```
Recv-Q 0          → fine
Recv-Q 40         → the app isn't calling accept() fast enough
Recv-Q == Send-Q  → queue FULL, new connections dropped (SYN ignored)
```

**Persistent non-zero `Recv-Q` = users time out while the app looks healthy.** Fix both: raise the backlog **and** fix why the app isn't accepting.

### `ss -s` — and its discrepancy

```
Total: 2
TCP:   9 (estab 0, closed 8, orphaned 0, timewait 0)

Transport Total  IP  IPv6
TCP        1      1    0
```

**The summary counts every socket the kernel knows about (including closed ones being reaped). The table counts only open ones.** `9` vs `1` is not a bug.

**Watch: `estab` climbing with no matching `closed` = connection leak.**

### Part B — finding what holds a port

```
OSError: [Errno 98] Address already in use

lsof -i :8080
python3 2659 root 3u IPv4 397265 0t0 TCP *:http-alt (LISTEN)
                                              ↑ 8080 resolved to a service name
```

**Use `-P -n` to keep it numeric:**

| Flag | Prevents |
|---|---|
| **`-P`** | port → service-name resolution |
| **`-n`** | IP → hostname resolution |

**The command to memorise:**

```bash
lsof -t -i:8080 | xargs kill
```

`-t` = terse, PIDs only. **Works regardless of job numbers** — `kill %1` failed in this session because job numbers shift as jobs exit.

### Part C — file descriptor limits

```
ulimit -n     1,048,576    ← soft (per process)
ulimit -Hn    1,048,576    ← hard (ceiling for soft)
fs.file-max     639,726    ← SYSTEM-WIDE across all processes
somaxconn         4,096    ← listen backlog ceiling
```

| | Means | Raise above? |
|---|---|---|
| **soft** (`-n`) | current limit | yes, up to hard |
| **hard** (`-Hn`) | ceiling | only root |

**The inconsistency: the per-process limit (1,048,576) exceeds the system-wide cap (639,726).** Whichever you hit first wins; `fs.file-max` is shared across *all* processes.

**The classic failure:**

```
ERROR: too many open files
ss -s                              ← count sockets
ls /proc/<pid>/fd | wc -l          ← THIS process's fd count
```

**fd baseline for a simple server = 4** (stdin, stdout, stderr, listening socket). **A process at 60,000 fds is leaking** — a leak is far more common than a genuinely insufficient limit.

### Part D — `curl -v` and its four failure stages

```
curl -v https://api.example.com
       ├─ 1. DNS      resolve name → IP
       ├─ 2. TCP      connect to IP:443
       ├─ 3. TLS      handshake + certificate verify
       └─ 4. HTTP     send request, read response
```

| Stage | Error | Means |
|---|---|---|
| **1. DNS** | `Could not resolve host` | name doesn't resolve |
| **2. TCP** | `Connection refused` | **nothing listening** — path is FINE |
| **2. TCP** | `Connection timed out` | **packets dropped** — SG / NACL / route table |
| **3. TLS** | `SSL certificate problem` | expired, wrong name, untrusted CA |
| **4. HTTP** | `< HTTP/1.1 502` | app up, **upstream broken** |

**Refused vs timed out is the distinction that matters:**

| | **Refused** | **Timed out** |
|---|---|---|
| Speed | **instant (0 ms)** | **slow** |
| What happened | packet arrived, host sent **RST** | packet **vanished** |
| Means | **network path is fine — service is down** | **a firewall/SG/NACL/route dropped it** |
| Fix | restart the app | fix the SG / route table |

**Getting these confused sends you debugging the app when the problem is a security group.**

### Measured signatures (this lab)

| Command | Error | exit |
|---|---|---|
| `localhost:8080` (nothing listening) | `Connection refused`, 0 ms | **7** |
| `localhost:9999` | `Connection refused`, 0 ms | **7** |
| `this-host-does-not-exist.invalid` | `Could not resolve host` | **6** |
| `10.255.255.1` | `timed out after 5002 ms` | **28** |

**`.invalid` is reserved by RFC 2606 — it can never resolve. `10.255.255.1` is RFC 1918 with nothing there — packets drop, so timeout not refusal.**

### Happy Eyeballs — a real gotcha

```
*   Trying [::1]:8080...
* Immediate connect fail for ::1: Cannot assign requested address   ← IPv6 absent
*   Trying 127.0.0.1:8080...
* Connected to localhost (127.0.0.1) port 8080
```

**curl tries IPv6 first, then IPv4.** **The first error is environment noise; the second is the real answer.** Collapsing them would have you chasing an IPv6 problem that doesn't exist.

### Per-stage timing — the profiling move

```bash
curl -s -o /dev/null -w "dns=%{time_namelookup} connect=%{time_connect} tls=%{time_appconnect} ttfb=%{time_starttransfer} total=%{time_total}\n" https://www.google.com
```

**Cumulative — subtract for stage cost:**

| Field | Cumulative to | Stage |
|---|---|---|
| `time_namelookup` | DNS done | DNS |
| `time_connect` | TCP done | TCP |
| `time_appconnect` | TLS done | TLS |
| `time_starttransfer` | first byte | **server think time (TTFB)** |
| `time_total` | finished | transfer |

**Measured:**

| | DNS | TCP | TLS | TTFB | XFER | Total |
|---|---|---|---|---|---|---|
| **cold** (first ever) | 29.9 | 1.8 | **402.8** | 243.4 | 53.4 | **731.3** |
| run1 | 44.5 | 2.2 | **48.3** | 77.2 | 16.5 | **188.7** |
| run2 | **3.0** | 1.9 | 58.2 | 236.0 | 48.8 | 347.9 |
| run3 | **3.2** | 1.8 | **47.0** | 235.1 | 30.1 | 317.1 |

**Two stages collapsed with warmth:** DNS **14.6× faster** (resolver cache), TLS **8.6× faster** (cert chain cached + session ticket).

**But the total went UP** — TTFB swung 77 ms → 236 ms. **Once the connection stages are warm, the remaining time belongs to the server.** TTFB variance dwarfs every network optimisation.

**Why it matters operationally:** a fresh TLS handshake cost 403 ms. 1,000 API calls/minute without connection reuse = 400 seconds of handshake time per minute. **That is the entire argument for keep-alive, TLS session resumption, and connection pools.**

### Part E — `dig` and `nc`

```bash
dig google.com +short              # does it resolve?
dig @8.8.8.8 google.com +short     # my resolver, or the record?
nc -zv host 443                    # is the port open? (stage 2 only)
```

```
dig google.com +short           → 6 addresses
dig @8.8.8.8 google.com +short  → different address (geo-DNS)
```

| Result | Conclusion |
|---|---|
| default ✅, `@8.8.8.8` ✅ | DNS fine |
| default ❌, `@8.8.8.8` ✅ | **your resolver is broken** → `/etc/resolv.conf` |
| both ❌ | record doesn't exist, or egress blocked |
| different IPs | normal — geo/round-robin |

**`nc -zv` isolates stage 2** — no DNS ambiguity, no TLS, no HTTP. **When `curl` fails, `nc` tells you whether the network layer or something above it broke.**

**`nc` reports both address families:**

```
nc: connect to localhost (127.0.0.1) port 8080 failed: Connection refused   ← the answer
nc: connect to localhost (::1) port 8080 failed: Cannot assign requested address  ← noise
```

### Interview answer

> *"Connection refused means the path is fine and the service is down. Timed out means a firewall, security group or NACL dropped it. Then `curl -w` tells me whether the remaining time is DNS, TLS, or the server."*

---

## Block 6 — `strace`

### `strace -c` — and reading the right end of the list

```bash
strace -c curl -s -o /dev/null https://www.google.com 2>&1 | head -15
```

**`strace -c` sorts by time DESCENDING — use `head`, not `tail`.** `tail -20` gives the *cheapest* syscalls (each 0.0000xx s) and cuts off the expensive ones.

**The number that matters:**

```
100.00   0.029046   36   796   16 total
         ↑ total syscall time 29 ms
                                 ↑ 796 syscalls
```

**29 ms of syscall time for a 190–350 ms request.**

> **The syscalls are cheap. 92% of the request is spent WAITING, not executing.**

**Rule: if `strace -c`'s total is a small fraction of wall-clock time, the process is blocked, not busy.**

### `strace -f -e trace=network` — the connect story

```
socket(AF_UNIX, SOCK_STREAM|SOCK_CLOEXEC|SOCK_NONBLOCK, 0) = 3
connect(3, {sa_family=AF_UNIX, sun_path="/var/run/nscd/socket"}, 110) = -1 ENOENT
socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP) = 5
connect(5, {::1:9999}) = -1 EADDRNOTAVAIL
socket(AF_INET, SOCK_STREAM, IPPROTO_TCP) = 5
connect(5, {127.0.0.1:9999}) = -1 EINPROGRESS
```

| Line | Meaning |
|---|---|
| `connect(.../nscd/socket) = ENOENT` | glibc tried the **name service cache daemon** — not running. **Harmless**, appears on every Linux box |
| `EADDRNOTAVAIL` on `::1` | **IPv6 unavailable** — matches curl's "Cannot assign requested address" |
| `socket(AF_INET)` → `127.0.0.1` | **falls back to IPv4** — Happy Eyeballs at syscall level |
| **`connect(...) = -1 EINPROGRESS`** | **not an error — a non-blocking connect was STARTED** |

### The `EINPROGRESS` trap

**`EINPROGRESS` means "attempt initiated."** The result arrives later and is read with `getsockopt`:

```bash
strace -f -e trace=network,getsockopt curl -s -o /dev/null http://localhost:9999 2>&1 | grep -E "connect\(5|SO_ERROR"
```

```
connect(5, {127.0.0.1:9999}) = -1 EINPROGRESS
getsockopt(5, SOL_SOCKET, SO_ERROR, [ECONNREFUSED], [4]) = 0
                                  ↑ the REAL error behind curl: (7)
```

**Every modern async client uses non-blocking sockets. You cannot read the failure from `connect()` — you must check `SO_ERROR` afterwards.** Grepping only `connect` in an incident shows `EINPROGRESS` and looks like nothing failed.

### `strace -p` does not work in containers

```
ptrace(PTRACE_SEIZE, ...) = -1 EPERM (Operation not permitted)
```

**Docker drops `CAP_SYS_PTRACE` by default.**

**Workarounds:** `--cap-add=SYS_PTRACE` · start the process *under* strace instead of attaching · read the app's own logs.

### Container limitations summary (all confirmed this session)

| Tool | Works? | Why not |
|---|---|---|
| `uptime`, `vmstat`, `free`, `df` | ✅ | read `/proc` |
| `iostat`, `pidstat`, `ss`, `lsof` | ✅ | read `/proc` |
| **`iotop`** | ❌ | needs `CONFIG_TASKSTATS` netlink |
| **`strace -p`** | ❌ | needs `CAP_SYS_PTRACE` |
| **`dmesg`** | ❌ | needs `CAP_SYSLOG` |
| `sar` history | ❌ | needs the systemd collector |

---

## Block 7 — Three blind scenarios

### Scenario 1 — CPU saturation

**Ticket:** "app box feels sluggish since ~20 minutes ago, nothing deployed, no errors in logs."

**Diagnosis:**

```
uptime → load 5.00, 3.47, 1.57     ← RISING (15-min much lower than 1-min)
nproc  → 4          5.00 ÷ 4 = 1.25 → oversubscribed
vmstat → r=5, us=99–100, id=0, wa=0 → CPU-bound, no I/O wait
top    → 5 × sysmon.sh at 100%/50%
pidstat→ each ~80% CPU, ~20% %wait → 4 cores ÷ 5 processes = 0.8
```

**The arithmetic that proves it:** every process at ~80% CPU with ~20% `%wait`, summing to 100. **The 20% is the oversubscription factor** — the processes aren't slow, they're competing.

| Column | High means |
|---|---|
| `%usr` | doing real work |
| **`%wait`** | **ready but no CPU — starvation** |
| `%system` | syscall-heavy |

**Root cause:** `/opt/app/sysmon.sh` = `while :; do :; done` — an infinite loop with a **no-op body and no `sleep`**.

- `:` is the POSIX no-op, returns 0 → `while :` = loop forever
- No `sleep` → runs as fast as the CPU allows → 100% CPU, 0% productive
- Five copies → **cron without a lock file**: cron assumes jobs terminate; an infinite loop accumulates one instance per minute

**Fix:**

```bash
pkill -TERM -f "opt/app/sysmon"
sleep 3
pgrep -a -f "opt/app/sysmon" || echo clean
```

**Recovery contrast (Block 1 proven live):**

```
           before      after
vmstat r:    3     →    2 → 0 → 0        ← INSTANT
us:         74%    →   42% → 0% → 0%     ← INSTANT
id:         25%    →   57% → 99% → 100%
load:       ~3     →   1.59, 1.20, 1.34  ← STILL ELEVATED
```

**`r` recovered in one second; load average needed minutes.** **Verify with `vmstat r`, don't verify with `uptime`.**

**Prevention:**

| Layer | Mechanism |
|---|---|
| **Prevent accumulation** | `flock -n` on the script / `* * * * * flock -n /var/lock/x.lock /opt/app/sysmon.sh` |
| **Contain the damage** | `CPUQuota=20%` (systemd) · `--cpus=0.5` (Docker) · `resources.limits.cpu` (K8s) · ECS task `cpu` |
| **Alert** | `CPUUtilization > 80%` for **2 consecutive 5-min periods** · or **process count > 1** for a single-instance daemon |

**`EvaluationPeriods: 2` matters** — one 5-minute window over 80% is normal during a deploy; two consecutive means sustained.

#### ⚠️ The error made here — and it was the important one

**First answer to "the fix" was "add more CPU."** **Wrong.**

```
5 busy loops on 4 cores   → each 80%, users slow
5 busy loops on 40 cores  → consume 5 cores, 35 idle
                          → symptom gone, FAULT STILL RUNNING
```

| | Add capacity | Kill the process |
|---|---|---|
| Symptom | gone | gone |
| The waste | still burning CPU you pay for | stopped |
| Next week | more loops appear | no recurrence |
| Root cause | never found | found |

**The rule:** *"Before scaling, ask whether the CPU is being used productively. Productive (real traffic, real computation) → scale. Not productive (spin loop, retry storm, runaway recursion) → stop it. Scaling hides bugs."*

**How to tell them apart:** read what the process does. `wchan = 0` with no I/O = spinning.

**`kill -TERM` first, `kill -9` last** — SIGKILL gives no chance to flush buffers or release locks.

---

### Scenario 2 — deleted-but-open file (leaked disk space)

**Ticket:** "`/tmp` filled up. I deleted everything — `du -sh /tmp` now says 16K. But `df -h /` still reports 12G used and hasn't moved in an hour."

**Diagnosis:**

```
df -h /     → 12G used       (baseline was 8.1G)
du -sh /tmp → 16K            ← the filesystem and the tree walk disagree

lsof +L1
sh     476  root  3r  REG  3145728000  NLINK 0  /tmp/app-cache.db (deleted)
sleep  483  root  3r  REG  3145728000  NLINK 0  /tmp/app-cache.db (deleted)
```

**`NLINK 0` IS the evidence:**

| Field | Meaning |
|---|---|
| `FD 3r` | open, read-only, on fd 3 |
| **`NLINK 0`** | **zero directory entries — `rm` succeeded** |
| `SIZE/OFF 3145728000` | **3.0 GB of blocks still allocated** |

**`lsof +L1` = files with link count < 1** (`-L` = link count, `1` = threshold).

**Why `rm` didn't free it:**

```
before:  /tmp/app-cache.db → inode 138671 → 3GB blocks   nlink=1, fds=1
after:   (no name)         → inode 138671 → 3GB blocks   nlink=0, fds=1  ← STILL ALLOCATED
```

**The kernel frees blocks only when `nlink == 0` AND the last fd closes.** `rm` removes the name; the process still holds fd 3.

**Fix — the no-restart version:**

```bash
truncate -s 0 /proc/483/fd/3      # reclaim space through the process's own fd
df -h /                            # 12G → 8.1G  ✅ instantly
kill 483                           # then remove the inode
lsof +L1                           # now empty
```

**Verified:** `df` fell **12G → 8.1G** while `lsof` still showed the file with `SIZE/OFF = 0`. **The inode lingers until the last fd closes; the space was already gone.**

| Action | Frees blocks | Frees inode | Process survives |
|---|---|---|---|
| `rm` (open) | ❌ | ❌ | ✅ |
| **`truncate -s 0 /proc/PID/fd/N`** | ✅ | ❌ | ✅ |
| `kill` | ✅ | ✅ | ❌ |

**Choose by whether the process must survive:** live nginx holding a log → truncate. Dead `sleep` → kill.

**Prevention:**

| Layer | Mechanism |
|---|---|
| **Never `rm` an open file** | `logrotate` with **`copytruncate`** (same inode, same fd) or **`postrotate` + reload** (clean, no data loss) |
| **Make it impossible** | proper temp-file APIs · runtime-owned cache · stop the service before cleanup · tmpfs for `/tmp` |
| **Detect** | **`df` vs `du` divergence > 1 GB** · `lsof +L1` with any file > 1 GB |

**The key insight: disk-usage alerting would have missed this entirely** — `df` said **5% used**. Only a `df`-vs-`du` comparison or a dedicated `lsof +L1` check catches a space leak.

---

### Scenario 3 — OOM kill (worked through, no container)

**Setup (for reference):**

```cmd
docker run -d --name oomtest --memory=128m python:3.12-slim python -c "x=bytearray(300*1024*1024); input()"
```

**Expected:**

```cmd
docker ps -a --filter name=oomtest
oomtest  Exited (137) 5 seconds ago

docker inspect oomtest --format "{{.State.ExitCode}} {{.State.OOMKilled}}"
137 true
```

**Diagnosis:**

| Check | Output | Proves |
|---|---|---|
| `docker ps -a` | `Exited (137)` | SIGKILL (128+9) |
| `…OOMKilled` | **`true`** | **the OOM killer, not an explicit kill** |
| `…OOMKilled` | `false` | someone ran `docker kill`, or a stop timeout |
| `/sys/fs/cgroup/memory.max` | `134217728` | 128 MiB ceiling |
| `/sys/fs/cgroup/memory.current` | ≈ the max | pinned at the limit |
| `dmesg \| grep -i oom` | **`Operation not permitted`** | no `CAP_SYSLOG` — expected |

**Exit-code table — the first thing to check:**

| Exit | OOMKilled | Meaning |
|---|---|---|
| 137 | **true** | memory limit exceeded |
| **137** | **false** | **explicit SIGKILL — docker kill, stop timeout, eviction** |
| 1 | false | app errored — read its logs |
| 143 | false | SIGTERM — clean stop (128+15) |

**The trap: an OOM-killed process leaves no trace.** Not in `top`, no error in the app log, no stack trace. **You look at the log, see it end mid-line, and conclude "it crashed." It didn't crash — it was killed.**

**Where the evidence lives:** `docker inspect` · the Docker daemon log (`kernel: Out of memory: Killed process`) · `journalctl -k` on the **host** · **ECS `stoppedReason: "OutOfMemoryError: Container killed due to memory usage"`** · K8s `lastState.terminated.reason: OOMKilled`.

**Fix — pick the right branch:**

| Pattern | Verdict |
|---|---|
| RSS **plateaus** and holds | legitimate need → **raise the limit** |
| RSS **climbs monotonically** to the limit | **leak** → fix the code or restart periodically |
| RSS spikes then drops | GC churn → tune |

**Raising the limit on a leak only delays the next OOM.**

**Prevention:**

| Layer | Mechanism |
|---|---|
| **Right-size** | `peak RSS over a week × 1.5` — never below observed peak |
| **Runtime heap sizing** | **`-XX:MaxRAMPercentage=75`** (Java 10+ container-aware) · Node `--max-old-space-size` |
| **Alert** | MemoryUtilization > 85% for 2 periods · **`OOMKilled` count > 0** · restart count > 1 in 10 min |
| **Don't trust `dmesg`** | use `.State.OOMKilled`, ECS stopped reason, K8s pod status |

**The container-unaware heap bug — a genuinely common real cause:**

```
Host 16 GB → JVM sees 16 GB, sets max heap 4 GB
Limit 512 MB → OOMKilled in seconds
```

**Java 10+ is container-aware by default; Java 8 needs `-XX:+UseContainerSupport`.**

---

## Scorecard

| Block | Result |
|---|---|
| 1 — load average | ✅ **closed** (after correcting `us`+`id` "both high") |
| 2 — memory / OOM | ✅ **closed** (after correcting 137 as OOM-only) |
| 3 — space vs inodes | ✅ **closed** |
| 4 — disk I/O | ✅ **closed** |
| 5 — connections + reachability | ✅ **closed** |
| 6 — `strace` | ✅ **closed** |
| 7 — scenarios | ✅ **3/3 diagnosed** |

## Errors and corrections (the ones worth keeping)

| # | Said | Correct |
|---|---|---|
| 1 | "`us` and `id` are high → CPU-bound" | **`us + sy + id + wa + st = 100%`** — `us` high means `id` LOW |
| 2 | Scenario 1 evidence: "us and id are high" | `r` > `nproc` **and** `us` high **and** `id` low **and** `wa` ~0 |
| 3 | Scenario 1: "load 12/nproc 4 = serious, CPU-bound, add a core" | **`vmstat r=1, us=8%, id=90%`** → the container was idle; load avg is **host-wide** → escalate, don't scale |
| 4 | Exit 137 = OOM | **Two families** — memory **or** explicit SIGKILL → check `.State.OOMKilled` |
| 5 | `wa` = "idle time" | **`id` = idle with nothing to do; `wa` = idle because I/O is outstanding** |
| 6 | "reason `r` isn't alarming" (unanswered) | **I/O-bound work sits in `b`, not `r`** — load average counts `b` |
| 7 | Scenario 1 fix: "add more CPU capacity" | **Capacity fixes legitimate load; `kill` fixes fault load** |
| 8 | Scenario 2 fix: "delete the command" | **`rm` removes the NAME; blocks free only at `nlink=0` AND last fd closed → `truncate -s 0 /proc/PID/fd/N`** |
| 9 | `strace -c … \| tail -20` | **sorted descending — use `head`** or you read the cheapest syscalls |

## Five things to drill

1. **`r` vs `b`** — `r` = runnable, `b` = blocked on I/O. **I/O-bound work shows high `b`, low `r`, high `wa`** — which is why load average alone lies.
2. **`vmstat` and `iostat` line 1 = since-boot average. Skip it. Always.**
3. **"No space left on device" with space free = inodes.** Run `df -i` alongside `df -h`, every time.
4. **Exit 137 + `OOMKilled`** — 137 alone is ambiguous. The boolean splits "memory" from "someone killed it."
5. **`df` vs `du` disagree = deleted-but-open (`lsof +L1`) or hidden under a mount.** Reclaim with `truncate -s 0 /proc/PID/fd/N`, no restart.

## The two interview answers, verbatim

**"Production server is slow":**
> *"Load average against CPU count first. If it's high, check whether it's CPU or I/O wait — they need opposite fixes. High `r` and high `us` is CPU; high `wa` with high `b` is disk, and adding CPU won't help. Then find the process, and check disk space **and inodes** before assuming capacity."*

**"The service is unreachable":**
> *"`curl -v` localises it into four stages. `Could not resolve host` is DNS. `Connection refused` means the network path is fine and the service is down. `Connection timed out` means a security group, NACL or route table dropped it. `SSL certificate problem` is TLS. A 502 means the app is up but its upstream is broken. Then `curl -w` tells me whether the remaining latency is DNS, TLS, or the server."*

## CLI note (repeated mistake)

**`\` line continuation failed three times in `cmd.exe`.** cmd uses **`^`**, or nothing at all.

| Shell | Continuation |
|---|---|
| Git Bash | `\` |
| **cmd** | **`^`** |
| PowerShell | `` ` `` |

**When in doubt: one line.** cmd tolerates long commands.

---

## What I learned (in my own words)

*(fill in — 3–5 sentences: why does `r` beat load average? why does `rm` not free a deleted-but-open file, and what do you do instead? what would you say if asked "the service is down, where do you look?")*
