# Benchmark machine setup

Dell PowerEdge T440 · 2 × Intel Xeon Bronze 3204 · Fedora 45 Server

This folder holds the setup guide and every script it uses. Each step names the script to read and run. The scripts make the backups, apply the changes and check that every value is what it should be. What's left by hand is the BIOS, the reboots, and recovery from the GRUB menu.

---

## What's in this folder

| File | Purpose | Changes the system? |
|---|---|---|
| [README.md](README.md) | This guide | — |
| [GUIDE-full.md](GUIDE-full.md) | This guide with every script appended, to read or print as one document | — |
| [lib/common.sh](lib/common.sh) | The agreed values (CPUs, kernel parameters, packages, expected settings) and shared helpers | — |
| [scripts/00-preflight.sh](scripts/00-preflight.sh) | Step 0: right machine, tools present, fresh boot, leftovers from earlier attempts | No |
| [scripts/10-backup.sh](scripts/10-backup.sh) | Steps 1, 5a, 5g: backups B1, B3, B4 | Writes `~/bench-backup` |
| [scripts/20-cleanup.sh](scripts/20-cleanup.sh) | Step 2: removes the persistent changes of earlier attempts | With `--apply` |
| [scripts/30-install.sh](scripts/30-install.sh) | Step 3: installs the packages and benchctl | With `--apply` |
| [scripts/40-check-after-bios.sh](scripts/40-check-after-bios.sh) | Step 4: BIOS settings and the cleanup took effect | No |
| [scripts/50-kernel-cmdline.sh](scripts/50-kernel-cmdline.sh) | Step 5: adds the kernel parameters (takes backup B3 first) | With `--apply` |
| [scripts/60-check-after-kernel.sh](scripts/60-check-after-kernel.sh) | Step 5: the parameters are active and will stay | No |
| [scripts/70-check-session.sh](scripts/70-check-session.sh) | Step 6: every setting of `benchctl apply` has its expected value | No¹ |
| [scripts/80-revert-kernel.sh](scripts/80-revert-kernel.sh) | Recovery R2, step 8: removes the kernel parameters | With `--apply` |
| [scripts/90-remove-tools.sh](scripts/90-remove-tools.sh) | Step 8: removes benchctl, optionally the packages | With `--apply` |
| [benchctl.sh](benchctl.sh) | The per-session tool, installed as `/usr/local/sbin/benchctl` | — |
| [make-full-guide.sh](make-full-guide.sh) | Rebuilds GUIDE-full.md and SHA256SUMS after you edit anything | — |
| SHA256SUMS | Checksums of every file | — |

¹ It keeps the thermal throttle counter in `/run` to compare on the next check. It also runs one tiny command through `benchctl run`, which moves your other processes off node 1 just as every run does.

**About embedding.** Markdown can't include other files: GitHub, GitLab, VS Code and most viewers show links like the ones above, which open each script. Site builders such as mdBook (`{{#include}}`) and MkDocs (snippets) can include files, but only when you build a site with them. GUIDE-full.md covers the same need without extra tools. `make-full-guide.sh` generates it from the files here, so it never goes out of date.

## How the scripts behave

- **Run them from this folder, with sudo, from the account you'll benchmark with:** `sudo ./scripts/NN-name.sh`. That account's home holds the backups (`~/bench-backup`), and node 1 is left open to it.
- **Scripts that change something do a dry run by default.** They print every command they would run and change nothing. Add `--apply` to make the changes. With `--apply` they stop at the first command that fails, then check their own result.
- **Check scripts change nothing.** They print PASS, WARN or FAIL for each item and end with a count. They exit with status 1 if anything failed. WARN means "have a look", not "broken".
- **To read a script before running it:** `less scripts/NN-name.sh`. Each one starts with a comment saying what it does.
- **The agreed values live in [lib/common.sh](lib/common.sh).** Change them there, not in the scripts. Run `./make-full-guide.sh` after editing anything.

---

## At a glance

**CPU layout.** Each socket is a NUMA node with 6 cores. There is no Hyper-Threading and no Turbo Boost, so base and maximum are both 1.9 GHz.

| NUMA node | CPUs | Role | Devices attached |
|---|---|---|---|
| 0 | 0, 2, 4, 6, 8, 10 | Housekeeping: system services, IRQs, kernel threads, your logins | All 4 NICs, `sda`, `sdb` |
| 1 | 1, 3, 5, 7, 9, 11 | Benchmarks and profiling only | none |

**What persists and what doesn't.**

| Change | Where it lives | Survives a reboot? | How to undo |
|---|---|---|---|
| Kernel command line (4 parameters) | Boot entries | Yes | R2 |
| BIOS settings | Firmware | Yes | R6 |
| benchctl and the tools it uses | `/usr/local/sbin`, RPM packages | Yes, as files only; nothing runs at boot | Step 8 |
| Everything `sudo benchctl apply` does | `/proc`, `/sys`, `/run` | **No** | Reboot |
| GRUB menu always visible (optional) | GRUB environment | Yes | `80-revert-kernel.sh` |

**Setup takes two reboots:** one for the BIOS settings (step 4) and one for the kernel command line (step 5). Each reboot changes only one thing, so if something goes wrong you know which change caused it.

## Backups: what and when

| # | What | When | How |
|---|---|---|---|
| B1 | Boot configuration, files earlier attempts touched, service states, system snapshot | Step 1, before any change | `sudo ./scripts/10-backup.sh original` |
| B2 | BIOS configuration | Step 1 with iDRAC, otherwise at the start of step 4 | iDRAC export, or photos of the BIOS screens |
| B3 | The same as B1, after the cleanup | Step 5, just before the kernel change | Taken automatically by `50-kernel-cmdline.sh --apply` |
| B4 | The same, once everything works | Step 5, after the checks pass | `sudo ./scripts/10-backup.sh working` |

Every backup run also packs the whole `~/bench-backup` folder into `~/bench-backup.tar.gz`. Copy that archive off the machine after steps 1 and 5. A backup kept only on a machine that won't boot can't help you. Existing backups are never overwritten; `--again` saves another copy with a timestamp.

---

## Before you start

1. **Copy this folder onto the machine and check it arrived intact:**

   ```bash
   tar -xzf bench-setup.tar.gz -C ~ && cd ~/bench-setup
   sha256sum -c SHA256SUMS          # every line must say OK
   ```

2. **Make sure you have console access:** a monitor and keyboard, or the iDRAC Virtual Console. Step 4 (BIOS) and recovery from GRUB (R1) need it; SSH can't reach either.
3. **Start from a freshly booted machine.** Don't run `benchctl apply` first: it masks tuned until the next reboot, and step 2 needs tuned running.
4. **Optional:** have a Fedora 45 Server USB stick for last-resort recovery (R4).

## Step 0 — Preflight

```bash
sudo ./scripts/00-preflight.sh
```

It confirms the machine (CPU model, 2 sockets, CPUs per node, devices on node 0), the tools, and that nothing from benchctl is active. Under "Left over from earlier attempts" it lists what step 2 will remove. Continue when it reports no FAIL.

## Step 1 — Back up

```bash
sudo ./scripts/10-backup.sh original
```

This saves backup B1 to `~/bench-backup/1-original` and packs `~/bench-backup.tar.gz`. **Copy the archive off the machine.**

**BIOS (B2).** With iDRAC access, export a Server Configuration Profile:
1. In the iDRAC9 web interface, go to **Configuration → Server Configuration Profile → Export**.
2. Set **Location Type** to Local, give it a file name, and under **Export Components** select **BIOS**.
3. Use **Export type: Basic** and keep the file off the machine.

Without iDRAC access, photograph the BIOS screens at the start of step 4, before changing anything.

Don't update the BIOS while you're benchmarking: a firmware update changes results. The backup records the BIOS version, and step 4's check compares against it.

## Step 2 — Remove the changes from earlier attempts

```bash
sudo ./scripts/20-cleanup.sh            # read what it would do
sudo ./scripts/20-cleanup.sh --apply
```

It switches tuned back to its recommended profile and deletes the custom one. It removes the old sysctl files and the empty zram file, resets irqbalance, tuned and the timers to Fedora's defaults, and removes old kernel parameters. It finishes by checking that all of that is gone.

Two things stay manual:
- **Swap lines in `/etc/fstab`:** if it warns about commented-out swap lines that you commented out for this project, uncomment them with `sudoedit /etc/fstab`.
- **tuned itself:** if you installed tuned only for this project, you may remove it with `sudo dnf remove tuned`.

Nothing takes effect until the reboot in step 4.

## Step 3 — Install the tools and benchctl

```bash
sudo ./scripts/30-install.sh            # read what it would do
sudo ./scripts/30-install.sh --apply
```

It installs whichever of numactl, perf, kernel-tools (turbostat) and hyperfine are missing, and installs `benchctl.sh` as `/usr/local/sbin/benchctl`. If the machine can't reach the Fedora repositories, download the RPMs on another Fedora 45 machine, copy them over and run `sudo dnf install ./*.rpm`.

## Step 4 — Reboot 1: BIOS settings

1. Run `sudo systemctl reboot` and watch the console.
2. At the Dell logo, press **F2** (System Setup).
3. Go to **System Setup Main Menu → System BIOS → System Profile Settings**.
4. If you couldn't export the BIOS in step 1, photograph this screen and **Memory Settings** now (B2).
5. Set **System Profile** to **Custom**. The other options are read-only until you do.
6. Change the settings:

| Setting | Set to | Why |
|---|---|---|
| CPU Power Management | **OS DBPM** | Required. Lets Linux control the core clocks. With the default, System DBPM (DAPC), Linux has no frequency driver. |
| Uncore Frequency | **Dynamic** | Required. "Maximum" fixes the uncore at its top speed, so `lowest` mode can't lower it. |
| Monitor/Mwait | **Enabled** | Required. Linux's idle driver uses it. |
| C States, C1E | Enabled (default) | benchctl turns off the deeper idle states for the session only. |
| Energy Efficient Policy | default | benchctl sets the energy bias for the session. |
| CPU Interconnect Bus Link Power Management | **Disabled** | Stops the links between the sockets from sleeping. Waking them adds latency, and your disk reads cross them. Only the BIOS controls this. |
| PCI ASPM L1 Link Power Management | **Disabled** | The same for the PCIe links to the disk controller and NICs. |
| Memory Patrol Scrub | Disabled (optional) | No background scrubbing of all memory. The trade-off: memory errors are only found when the data is read. |
| Memory Frequency / Memory Refresh Rate / Write Data CRC | Maximum Performance / 1x / Disabled (defaults) | Already right. DDR4-2133 is this CPU's limit. |
| Turbo Boost, Logical Processor | leave | No effect on the Bronze 3204. |

7. Under **Memory Settings**, check that **Node Interleaving** is **Disabled**. It must be, or Linux wouldn't show two NUMA nodes.
8. Leave the **Processor Settings** (prefetchers and so on) at their defaults. They're part of what you're measuring.
9. Click **Back**, then **Finish**, and answer **Yes** to save. On the main menu, click **Finish** again and confirm the exit. The machine boots Fedora.

Then check:

```bash
sudo ./scripts/40-check-after-bios.sh
```

Each BIOS check names the setting to fix if it fails. For example, "no frequency driver" means CPU Power Management isn't OS DBPM, and "fixed at … MHz" means Uncore Frequency isn't Dynamic. The script also confirms that step 2's cleanup is active. This is a good moment to record baseline numbers on the untuned machine.

## Step 5 — Reboot 2: kernel command line

```bash
sudo ./scripts/50-kernel-cmdline.sh                            # read what it would do
sudo ./scripts/50-kernel-cmdline.sh --apply --show-grub-menu   # takes backup B3 first
sudo systemctl reboot                                           # console open; R1 if it doesn't boot
sudo ./scripts/60-check-after-kernel.sh
sudo ./scripts/10-backup.sh working                             # backup B4; copy the archive off the machine
```

The parameters are `mitigations=off isolcpus=managed_irq,1,3,5,7,9,11 rcu_nocbs=1,3,5,7,9,11 tsc=reliable`.

- `--show-grub-menu` is optional. Fedora hides the GRUB menu after a successful boot; this flag keeps it visible, which makes recovery (R1) easier. `80-revert-kernel.sh` hides it again.
- `50-kernel-cmdline.sh` checks every boot entry and the files new kernels take their parameters from. A WARN about `/etc/default/grub` or `/etc/kernel/cmdline` means a future kernel update may install a kernel without the parameters (see R5).
- `60-check-after-kernel.sh` confirms the running kernel has the parameters, that the TSC is the clocksource, that RCU work is offloaded from node 1, and which CPU-vulnerability mitigations remain.

Setup is complete. From here on, only steps 6 and 7 repeat.

## Step 6 — After every boot

```bash
# 1. Log in first: open every SSH or console session you'll use.
sudo benchctl apply lowest                 # 'lowest' for tracing, 'base' for TMA and timing
sudo ./scripts/70-check-session.sh         # every setting checked against its expected value
```

Logging in first matters because `apply` also moves the root-owned helper processes of sessions that already exist, which `benchctl run` can't move on its own.

`70-check-session.sh` checks:
- the kernel parameters and the clocksource;
- core clocks: governor, pinned frequency, measured frequency, energy bias;
- uncore clocks: limits and actual frequency;
- idle states on every CPU;
- every sysctl;
- transparent huge pages, KSM and swap;
- that the daemons are stopped and masked, and that no timers are active;
- where systemd may run things;
- where the workqueues, kernel threads and interrupts run;
- processes that could still reach node 1;
- thermal throttling since the previous check;
- that perf, TopdownL1 and `benchctl run` work for your account.

Expected WARNs:
- **Storage queue interrupts** listed under interrupts. They stay idle unless node 1 does disk I/O.
- **Root-owned processes from sessions opened after `apply`.** Run `sudo benchctl apply` again to move them; it's harmless to re-run.

For a quick look without the checks, `benchctl status` shows the same settings.

## Step 7 — Benchmarking and profiling

No sudo is needed. `benchctl run` does four things:
- moves your other processes off node 1;
- starts the command on node 1 with its memory on node 1;
- gives it a fixed environment;
- turns off address-space randomisation (ASLR) for it.

```bash
# Tracing and profiling: 'lowest' clocks
benchctl run -C ./your_binary -- perf record -g -o /dev/shm/startup.data -- ./your_binary
benchctl run -C ./your_binary -- perf trace -o /dev/shm/startup.trace -- ./your_binary

# TMA and timing: 'base' clocks
sudo benchctl clocks base
benchctl run -- perf stat -M TopdownL1 -- ./your_binary
benchctl run -- hyperfine -N --warmup 5 --runs 50 ./your_binary
benchctl run -- hyperfine -N --prepare 'dd if=./your_binary iflag=nocache count=0 status=none' --runs 30 ./your_binary

# After a series of runs: checks again, including throttling since the last check
sudo ./scripts/70-check-session.sh > "results/check-$(date +%F-%H%M).txt"
benchctl status > "results/status-$(date +%F-%H%M).txt"
```

- `-C FILE` drops FILE and its shared libraries from the page cache first, without root. Pages other processes have mapped (libc) and file metadata stay cached. For a completely cold start, run `sudo sysctl -w vm.drop_caches=3` before the run.
- Writing perf output to `/dev/shm` keeps disk writes out of the trace.
- TMA proportions are only representative at `base`. At `lowest`, memory costs fewer core cycles, so the profile looks less memory-bound than it really is.
- A FAIL for thermal throttling invalidates the runs made since the previous check.
- An SSH session opened during a run may be scheduled on node 1 until the next `benchctl run` moves it.

## Step 8 — Ending a session or removing everything

| Goal | Do this |
|---|---|
| Back to a normal machine (keeps the kernel and BIOS changes) | `sudo systemctl reboot` |
| Remove the kernel parameters (and hide the GRUB menu again) | `sudo ./scripts/80-revert-kernel.sh --apply`, then reboot |
| Restore the BIOS | R6 |
| Remove benchctl | `sudo ./scripts/90-remove-tools.sh --apply` |
| …and the packages step 3 installed | `sudo ./scripts/90-remove-tools.sh --apply --packages` |

---

## Recovery (everything in one place)

### R1. Boot once without the new parameters

Use this when the machine won't boot, or boots but misbehaves, after step 5.

1. Open the console (monitor or iDRAC Virtual Console) and reboot.
2. After the Dell logo, **hold the left Shift key**, or press **F8** repeatedly, until the GRUB menu appears. With `--show-grub-menu` it appears anyway. Esc also works, but on some machines it opens the firmware setup instead.
3. Highlight the top entry and press **e**.
4. Find the line that starts with `linux`. Use the arrow keys and Delete/Backspace to remove `mitigations=off`, `isolcpus=…`, `rcu_nocbs=…` and `tsc=reliable`.
5. Press **Ctrl-X** (or **F10**) to boot. The edit applies to this boot only.
6. Once you're in, make it permanent with R2.

### R2. Remove the parameters permanently

```bash
sudo ./scripts/80-revert-kernel.sh            # read what it would do
sudo ./scripts/80-revert-kernel.sh --apply
sudo systemctl reboot
```

Without the scripts, the same with grubby:

```bash
sudo grubby --update-kernel=ALL --remove-args="mitigations isolcpus rcu_nocbs tsc"
sudo grubby --info=ALL | grep -E '^(kernel|args)'   # check they're gone
```

### R3. Compare with or restore from the backups

```bash
sudo ./scripts/80-revert-kernel.sh --apply --restore-files
```

With `--apply`, `80-revert-kernel.sh` removes the parameters and then compares `/etc/default/grub` and `/etc/kernel/cmdline` with backup B3, showing a diff for any that still differ. `--restore-files` copies the backed-up versions back and restores their SELinux labels.

Fix the boot entries themselves with grubby (R2), not by copying the saved `loader-entries` back. After a kernel update, the saved entries point to kernels that no longer exist. Use the backups as a reference only:
- `1-original`: the state before step 2;
- `2-before-cmdline`: the state before the kernel change;
- `3-working`: the known-good benchmark setup.

Each backup has a `MANIFEST.txt` with checksums.

### R4. Nothing boots and GRUB can't be reached

1. Insert the Fedora 45 Server USB stick and reboot. Press **F11** at the Dell logo to open the Boot Manager, and boot from the stick.
2. Choose **Troubleshooting → Rescue a Fedora system**.
3. Choose **1) Continue**. This mounts the installed system under `/mnt/sysroot`.
4. Run:

   ```bash
   chroot /mnt/sysroot
   grubby --update-kernel=ALL --remove-args="mitigations isolcpus rcu_nocbs tsc"
   exit
   reboot
   ```

### R5. After a kernel update

If `sudo benchctl apply` warns that the command line lacks a parameter, or `70-check-session.sh` fails its first check, the new kernel was installed without the parameters. Run `sudo ./scripts/50-kernel-cmdline.sh --apply`, reboot, then run `60-check-after-kernel.sh`.

### R6. BIOS settings

Use any of these:
- In **F2 → System BIOS → System Profile Settings**, set **System Profile** back to its original value (Dell's default is Performance Per Watt Optimized (DAPC)). Every setting the profile controls goes back to that profile's values. Then use Finish, Yes, Finish.
- Use your photos from step 1 or 4 to set each value back by hand.
- In iDRAC, go to **Configuration → Server Configuration Profile → Import** and import the B2 export.

None of the BIOS changes in step 4 stop the machine from booting.

### R7. Anything `benchctl apply` changed

Reboot. Nothing it does survives a reboot, so there's nothing to restore.

---

## Reference

### Kernel parameters

| Parameter | Effect |
|---|---|
| `mitigations=off` | Turns off the kernel's CPU-vulnerability mitigations. They make syscalls and page faults, the bulk of process startup, more expensive. Acceptable only because this machine is isolated and not in production. |
| `isolcpus=managed_irq,1,3,5,7,9,11` | Keeps managed interrupts (multi-queue storage) off node 1. These can't be moved at runtime. There's no `domain` flag, so the scheduler still balances threads across node 1. |
| `rcu_nocbs=1,3,5,7,9,11` | RCU callbacks run in kernel threads that benchctl places on node 0. |
| `tsc=reliable` | Stops the clocksource watchdog. Its timer visits every CPU twice a second and reads the slow HPET. |

### What `sudo benchctl apply` does, in order

1. Stops tuned, tuned-ppd, power-profiles-daemon, thermald and irqbalance, and masks them until reboot. tuned restores its own changes as it stops.
2. Stops all timers and turns swap off.
3. Sets these sysctls:
   - `perf_event_paranoid=-1`, `kptr_restrict=0`, `perf_cpu_time_max_percent=0`, `perf_event_mlock_kb=16384`
   - `nmi_watchdog=0`, `watchdog=0`
   - `numa_balancing=0`, `compaction_proactiveness=0`, `zone_reclaim_mode=0`
4. Turns transparent huge pages and KSM off.
5. Disables idle states deeper than C1 on every CPU.
6. Pins the core clocks: governor performance, min = max, energy bias set to performance.
7. Pins the uncore clocks of both sockets (min = max).
8. Confines PID 1, services and other users to node 0's CPUs and memory. Your account keeps node 1.
9. Moves kernel threads, unbound workqueues and IRQs to node 0.
10. Moves your existing processes to node 0.

### Clock modes

| Mode | Cores | Uncore | Use for |
|---|---|---|---|
| `lowest` | Lowest frequency (`cpuinfo_min_freq`) | Lowest (`initial_min_freq_khz`) | Tracing: event order and relative timing |
| `base` | 1.9 GHz | Highest (`initial_max_freq_khz`) | TMA and timing |
| either + `UNCORE_KHZ=…` | as above | the value you give | Your own uncore choice |

### Security note

`mitigations=off` and `perf_event_paranoid=-1` remove protections between local users and against CPU side channels. That's acceptable on this isolated, non-production machine, and the perf setting only lasts until a reboot.

---

# Appendix: the scripts

Generated by `make-full-guide.sh` from the files in this folder. Edit those files, then run it again; do not edit this copy.

## lib/common.sh

```bash
# shellcheck shell=bash
#
# lib/common.sh - the agreed settings and the helpers every script uses.
# Sourced by the scripts in scripts/; not meant to be run on its own.

set -uo pipefail
shopt -s nullglob

# ---------------------------------------------------------------------------
# The agreed configuration. Change values here, not in the scripts.
# ---------------------------------------------------------------------------

EXPECTED_CPU_MODEL="Bronze 3204"
EXPECTED_FEDORA=45
EXPECTED_ONLINE="0-11"
HK_NODE=0                     # housekeeping: services, IRQs, kernel threads, logins
BENCH_NODE=1                  # benchmarks and profiling only
HK_CPUS="0,2,4,6,8,10"
BENCH_CPUS="1,3,5,7,9,11"
BASE_KHZ=1900000              # Bronze 3204: base = max, no Turbo Boost

# Kernel command line added in step 5, and every key earlier attempts used.
KERNEL_ARGS=(mitigations=off "isolcpus=managed_irq,$BENCH_CPUS" "rcu_nocbs=$BENCH_CPUS" tsc=reliable)
KERNEL_ARG_KEYS=(mitigations isolcpus rcu_nocbs tsc)
OLD_ARG_KEYS=(nosmt isolcpus rcu_nocbs irqaffinity intel_idle.max_cstate nowatchdog
              transparent_hugepage tsc mitigations)

# Persistent changes made by earlier attempts; step 2 removes them.
OLD_SYSCTL_FILES=(/etc/sysctl.d/99-perf.conf /etc/sysctl.d/99-bench.conf)
OLD_TUNED_PROFILE=benchmark
OLD_TUNED_DIRS=(/etc/tuned/profiles/benchmark /etc/tuned/benchmark)
ZRAM_CONF=/etc/systemd/zram-generator.conf
PRESET_UNITS=(tuned.service irqbalance.service dnf-makecache.timer fstrim.timer plocate-updatedb.timer)

# Step 3.
PACKAGES=(numactl perf kernel-tools hyperfine)
BENCHCTL_DEST=/usr/local/sbin/benchctl

# What 'benchctl apply' leaves in place (checked in step 6). Keep in step with benchctl.sh.
SESSION_SYSCTLS=(
    kernel.perf_event_paranoid=-1
    kernel.kptr_restrict=0
    kernel.perf_cpu_time_max_percent=0
    kernel.perf_event_mlock_kb=16384
    kernel.nmi_watchdog=0
    kernel.watchdog=0
    kernel.numa_balancing=0
    vm.compaction_proactiveness=0
    vm.zone_reclaim_mode=0
)
SESSION_DAEMONS=(tuned-ppd.service power-profiles-daemon.service tuned.service
                 thermald.service irqbalance.service)

# ---------------------------------------------------------------------------
# Locations
# ---------------------------------------------------------------------------

CPU_SYS=${CPU_SYS:-/sys/devices/system/cpu}
NODE_SYS=${NODE_SYS:-/sys/devices/system/node}
UNCORE_SYS=${UNCORE_SYS:-$CPU_SYS/intel_uncore_frequency}
BUNDLE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# The benchmark account: whoever ran sudo, or BENCH_USER. Backups go to its home.
TARGET_USER=${BENCH_USER:-${SUDO_USER:-$(id -un)}}
TARGET_UID=$(id -u "$TARGET_USER" 2>/dev/null || true)
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
BACKUP_ROOT=${BACKUP_ROOT:-${TARGET_HOME:-/root}/bench-backup}
BACKUP_ARCHIVE=$(dirname "$BACKUP_ROOT")/bench-backup.tar.gz

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

if [ -t 1 ]; then
    C_OK=$'\e[32m' C_WARN=$'\e[33m' C_BAD=$'\e[31m' C_BOLD=$'\e[1m' C_OFF=$'\e[0m'
else
    C_OK="" C_WARN="" C_BAD="" C_BOLD="" C_OFF=""
fi
N_PASS=0 N_WARN=0 N_FAIL=0

section() { printf '\n%s== %s ==%s\n' "$C_BOLD" "$*" "$C_OFF"; }
pass()    { N_PASS=$(( N_PASS + 1 )); printf '  %sPASS%s  %s\n' "$C_OK" "$C_OFF" "$*"; }
warn()    { N_WARN=$(( N_WARN + 1 )); printf '  %sWARN%s  %s\n' "$C_WARN" "$C_OFF" "$*"; }
fail()    { N_FAIL=$(( N_FAIL + 1 )); printf '  %sFAIL%s  %s\n' "$C_BAD" "$C_OFF" "$*"; }
info()    { printf '  info  %s\n' "$*"; }
note()    { printf '%b\n' "$*"; }
die()     { printf '%sERROR%s %s\n' "$C_BAD" "$C_OFF" "$*" >&2; exit 1; }

# Final line of every check; its status is the script's exit status.
summary() {
    printf '\n%sResult:%s %d passed, %d warnings, %d failed\n' \
        "$C_BOLD" "$C_OFF" "$N_PASS" "$N_WARN" "$N_FAIL"
    (( N_FAIL == 0 ))
}

check_eq() {     # check_eq WHAT GOT WANT [warn]
    if [ "$2" = "$3" ]; then pass "$1: $2"; else "${4:-fail}" "$1: got '$2', expected '$3'"; fi
}

check_cpus() {   # check_cpus WHAT GOT WANT [warn]
    if same_cpus "$2" "$3"; then pass "$1: $2"; else "${4:-fail}" "$1: got '$2', expected '$3'"; fi
}

need_root() { [ "$(id -u)" -eq 0 ] || die "this needs root: run it as  sudo $0"; }

# ---------------------------------------------------------------------------
# Dry run / --apply
# ---------------------------------------------------------------------------

APPLY=0

shell_quote() {
    local a re='^[A-Za-z0-9_./=,:@%+-]+$'
    local -a out=()
    for a in "$@"; do
        if [[ $a =~ $re ]]; then out+=("$a"); else out+=("'${a//\'/\'\\\'\'}'"); fi
    done
    printf '%s' "${out[*]}"
}

# act COMMAND...: run it with --apply (stop if it fails), otherwise only show it.
act() {
    if (( APPLY )); then
        printf '  %s+ %s%s\n' "$C_BOLD" "$(shell_quote "$@")" "$C_OFF"
        "$@" || die "this command failed: $(shell_quote "$@")"
    else
        printf '  would run: %s\n' "$(shell_quote "$@")"
    fi
}

banner_dry_run() {
    (( APPLY )) && return 0
    printf '%sDry run: nothing is changed. Run again with --apply to make the changes shown.%s\n' \
        "$C_WARN" "$C_OFF"
}

# ---------------------------------------------------------------------------
# CPUs
# ---------------------------------------------------------------------------

expand_cpulist() {   # "0,2,4-6" or "0 2 4-6" -> "0 2 4 5 6"
    local item c
    local -a items out=()
    IFS=', ' read -ra items <<< "${1:-}"
    for item in "${items[@]}"; do
        [ -n "$item" ] || continue
        if [[ $item == *-* ]]; then
            for (( c = ${item%-*}; c <= ${item#*-}; c++ )); do out+=("$c"); done
        else
            out+=("$item")
        fi
    done
    (( ${#out[@]} )) || return 0
    printf '%s\n' "${out[@]}" | sort -nu | paste -sd' '
}

same_cpus()     { [ "$(expand_cpulist "$1")" = "$(expand_cpulist "$2")" ]; }

contains_cpus() {   # every CPU of $2 is in $1
    local have c
    have=" $(expand_cpulist "$1") "
    for c in $(expand_cpulist "$2"); do [[ $have == *" $c "* ]] || return 1; done
}

overlaps_cpus() {   # $1 and $2 share a CPU
    local have c
    have=" $(expand_cpulist "$1") "
    for c in $(expand_cpulist "$2"); do [[ $have == *" $c "* ]] && return 0; done
    return 1
}

mask_to_list() {    # "555" or "00000000,00000555" -> "0,2,4,6,8,10"
    local hex=${1//,/} i n bit digit
    local -a out=()
    hex=${hex#0x}
    n=${#hex}
    for (( i = 0; i < n; i++ )); do
        digit=$(( 16#${hex:n-1-i:1} ))
        for (( bit = 0; bit < 4; bit++ )); do
            if (( (digit >> bit) & 1 )); then out+=($(( i * 4 + bit ))); fi
        done
    done
    local IFS=,
    echo "${out[*]}"
}

node_cpus()    { cat "$NODE_SYS/node$1/cpulist" 2>/dev/null; }
cpu_model()    { awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo; }
bios_version() { cat /sys/class/dmi/id/bios_version 2>/dev/null; }
bios_info() {
    cat /sys/class/dmi/id/{sys_vendor,product_name,bios_version,bios_date} 2>/dev/null | paste -sd' '
}

device_node() {     # NUMA node of a device: walk up its sysfs path to a numa_node file
    local p
    p=$(readlink -f "$1")
    while [ -n "$p" ] && [ ! -e "$p/numa_node" ]; do p=${p%/*}; done
    cat "$p/numa_node" 2>/dev/null || echo "?"
}

# ---------------------------------------------------------------------------
# Processes
# ---------------------------------------------------------------------------

read_status() {     # read_status PID: sets P_NAME P_PPID P_UID P_ALLOWED
    local key val rest
    P_NAME="" P_PPID="" P_UID="" P_ALLOWED=""
    while read -r key val rest; do
        case $key in
            Name:) P_NAME=$val ;;
            PPid:) P_PPID=$val ;;
            Uid:)  P_UID=$val ;;
            Cpus_allowed_list:) P_ALLOWED=$val; break ;;
        esac
    done 2>/dev/null < "/proc/$1/status"
    [ -n "$P_ALLOWED" ]
}

is_kthread() { [ "$1" = 2 ] || [ "$P_PPID" = 2 ]; }   # after read_status PID

session_of() {      # session id of a process
    local s
    s=$(cat "/proc/$1/stat" 2>/dev/null) || return 0
    s=${s##*) }
    set -- $s
    echo "${4:-}"
}

names_summary() {   # "a b a" -> "a (2), b (1)"
    printf '%s\n' "$@" | sort | uniq -c | sort -rn | head -12 \
        | awk '{printf "%s%s (%d)", s, $2, $1; s = ", "}'
}

# ---------------------------------------------------------------------------
# Boot configuration
# ---------------------------------------------------------------------------

has_key() {         # has_key "ARGS" KEY: some token is KEY or KEY=...
    local - t
    set -f
    for t in $1; do [ "${t%%=*}" = "$2" ] && return 0; done
    return 1
}

has_token() {       # has_token "ARGS" TOKEN: exact token present
    local - t
    set -f
    for t in $1; do [ "$t" = "$2" ] && return 0; done
    return 1
}

tokens_with_keys() {   # tokens_with_keys "ARGS" KEY...: the tokens using those keys
    local - args=$1 t k
    set -f
    shift
    for t in $args; do
        for k in "$@"; do [ "${t%%=*}" = "$k" ] && printf '%s ' "$t"; done
    done
}

grubby_entries() {  # one line per boot entry: KERNEL<TAB>ARGS
    grubby --info=ALL 2>/dev/null | awk '
        /^kernel=/ { k = substr($0, 8); gsub(/"/, "", k) }
        /^args=/   { a = substr($0, 6); gsub(/^"|"$/, "", a); print k "\t" a }'
}

check_boot_entries() {   # every boot entry carries the agreed parameters
    local kernel args t missing n=0
    while IFS=$'\t' read -r kernel args; do
        n=$(( n + 1 )); missing=""
        for t in "${KERNEL_ARGS[@]}"; do has_token "$args" "$t" || missing+=" $t"; done
        if [ -z "$missing" ]; then
            pass "boot entry ${kernel##*/}: all parameters"
        elif [[ $kernel == *rescue* ]]; then
            warn "rescue entry ${kernel##*/} lacks:$missing (it stays a plain fallback)"
        else
            fail "boot entry ${kernel##*/} lacks:$missing"
        fi
    done < <(grubby_entries)
    (( n )) || fail "grubby lists no boot entries"
}

check_future_kernels() {  # the places new kernels take their parameters from
    local line t missing
    if [ -r /etc/default/grub ]; then
        line=$(sed -n 's/^GRUB_CMDLINE_LINUX=//p' /etc/default/grub | tr -d '"')
        missing=""
        for t in "${KERNEL_ARGS[@]}"; do has_token "$line" "$t" || missing+=" $t"; done
        if [ -z "$missing" ]; then pass "/etc/default/grub has the parameters"
        else warn "/etc/default/grub lacks:$missing (after the next kernel update, check that they are still active: see R5)"; fi
    fi
    if [ -r /etc/kernel/cmdline ]; then
        line=$(</etc/kernel/cmdline)
        missing=""
        for t in "${KERNEL_ARGS[@]}"; do has_token "$line" "$t" || missing+=" $t"; done
        if [ -z "$missing" ]; then pass "/etc/kernel/cmdline has the parameters"
        else warn "/etc/kernel/cmdline lacks:$missing (after the next kernel update, check that they are still active: see R5)"; fi
    fi
}

# ---------------------------------------------------------------------------
# Services
# ---------------------------------------------------------------------------

unit_installed() { [ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]; }

tuned_active() { tuned-adm active 2>/dev/null | sed -n 's/^Current active profile: //p'; }

top_units() {       # systemd's top-level slices and scopes, plus each user's slice
    systemctl list-units --type=slice,scope --state=active --no-legend --plain 2>/dev/null \
        | awk '{print $1}' | grep -E '^([^-]+|user-[0-9]+)\.(slice|scope)$'
}

commented_swap_lines() {   # line numbers of commented-out swap entries in /etc/fstab
    grep -nE '^[[:space:]]*#.*[[:space:]]swap[[:space:]]' /etc/fstab 2>/dev/null | cut -d: -f1 | paste -sd,
}
```

## scripts/00-preflight.sh

```bash
#!/bin/bash
#
# 00-preflight.sh - read-only checks before setup starts (step 0).
#
# Confirms this is the expected machine, that the tools the later steps need
# are present, and that benchctl hasn't been applied since the last boot.
# Lists the changes from earlier attempts that step 2 will remove.
# Changes nothing.
#
# Usage: sudo ./scripts/00-preflight.sh

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root

section "Machine"
model=$(cpu_model)
if [[ $model == *"$EXPECTED_CPU_MODEL"* ]]; then pass "CPU: $model"
else fail "CPU: $model (expected $EXPECTED_CPU_MODEL)"; fi
check_eq "sockets" "$(lscpu -p=SOCKET 2>/dev/null | grep -v '^#' | sort -u | wc -l)" 2
check_eq "online CPUs" "$(<"$CPU_SYS/online")" "$EXPECTED_ONLINE"
check_cpus "node $HK_NODE (housekeeping) CPUs" "$(node_cpus "$HK_NODE")" "$HK_CPUS"
check_cpus "node $BENCH_NODE (benchmarks) CPUs" "$(node_cpus "$BENCH_NODE")" "$BENCH_CPUS"
os=$(. /etc/os-release 2>/dev/null; echo "${ID:-?} ${VERSION_ID:-?}")
if [ "$os" = "fedora $EXPECTED_FEDORA" ]; then pass "OS: Fedora $EXPECTED_FEDORA"
else warn "OS: $os (these steps were written for Fedora $EXPECTED_FEDORA)"; fi
info "kernel $(uname -r); firmware: $(bios_info)"

section "Devices (all expected on node $HK_NODE)"
for dev in /sys/class/net/*/device /sys/block/*/device; do
    name=${dev%/device}; name=${name##*/}
    node=$(device_node "$dev")
    if [ "$node" = "$HK_NODE" ]; then pass "$name: node $node"; else warn "$name: node $node"; fi
done

section "Benchmark account"
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    pass "$TARGET_USER (uid $TARGET_UID); backups go to $BACKUP_ROOT"
else
    warn "run this with sudo from the account you will benchmark with (now: $TARGET_USER)"
fi

section "Tools"
for c in grubby grub2-editenv systemctl dnf rpm lscpu taskset setarch sysctl tar sha256sum; do
    if command -v "$c" >/dev/null; then pass "$c"; else fail "$c is missing"; fi
done
for c in numactl perf turbostat hyperfine; do
    if command -v "$c" >/dev/null; then pass "$c"; else info "$c not installed yet (step 3 installs it)"; fi
done
command -v lspci >/dev/null || info "lspci not installed: step 4 skips its PCIe link check (sudo dnf install pciutils)"
command -v tuned-adm >/dev/null || info "tuned is not installed"

section "Fresh boot"
masked=""
for u in "${SESSION_DAEMONS[@]}"; do
    [ "$(systemctl is-enabled "$u" 2>/dev/null)" = masked-runtime ] && masked+=" $u"
done
if [ -n "$masked" ] || compgen -G "/run/systemd/system.control/*/50-AllowedCPUs.conf" >/dev/null; then
    fail "benchctl apply has run since the last boot (masked:${masked:- none}): reboot before continuing"
else
    pass "no benchctl settings active"
fi

section "Left over from earlier attempts (step 2 removes these)"
n=0
for f in "${OLD_SYSCTL_FILES[@]}" "${OLD_TUNED_DIRS[@]}"; do
    if [ -e "$f" ]; then info "$f"; n=$(( n + 1 )); fi
done
if command -v tuned-adm >/dev/null && [ "$(tuned_active)" = "$OLD_TUNED_PROFILE" ]; then
    info "tuned profile '$OLD_TUNED_PROFILE' is active"; n=$(( n + 1 ))
fi
if [ -f "$ZRAM_CONF" ] && [ ! -s "$ZRAM_CONF" ]; then
    info "$ZRAM_CONF (empty: turns zram swap off)"; n=$(( n + 1 ))
fi
while IFS=$'\t' read -r kernel args; do
    old=$(tokens_with_keys "$args" "${OLD_ARG_KEYS[@]}")
    if [ -n "$old" ]; then info "boot entry ${kernel##*/}: $old"; n=$(( n + 1 )); fi
done < <(grubby_entries)
lines=$(commented_swap_lines)
if [ -n "$lines" ]; then
    info "/etc/fstab: commented-out swap entries at line $lines (check by hand)"; n=$(( n + 1 ))
fi
(( n )) || pass "nothing found"
for u in "${PRESET_UNITS[@]}"; do
    unit_installed "$u" && info "$u is $(systemctl is-enabled "$u" 2>/dev/null) (step 2 resets it to Fedora's default)"
done

section "Backups"
if [ -d "$BACKUP_ROOT/1-original" ]; then info "$BACKUP_ROOT/1-original already exists"
else info "none yet: step 1 makes them"; fi

note "\nReminder: steps 4 and 5 need console access (monitor and keyboard, or the iDRAC Virtual Console)."
summary
```

## scripts/10-backup.sh

```bash
#!/bin/bash
#
# 10-backup.sh - save the boot configuration, the files earlier attempts
# touched, service states and a snapshot of the system.
#
#   original         before any change (step 1, backup B1)        -> 1-original
#   before-cmdline   before the kernel change (step 5, backup B3)  -> 2-before-cmdline
#   working          once everything works (step 5, backup B4)     -> 3-working
#
# Backups go to ~/bench-backup of the account that ran sudo. An existing backup
# is never overwritten: --again saves another copy with a timestamp. Afterwards
# the whole folder is packed into ~/bench-backup.tar.gz to copy off the machine.
#
# Usage: sudo ./scripts/10-backup.sh original|before-cmdline|working [--again]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root

usage="usage: sudo $0 original|before-cmdline|working [--again]"
stage="" again=0
for a in "$@"; do
    case $a in
        original)       stage=1-original ;;
        before-cmdline) stage=2-before-cmdline ;;
        working)        stage=3-working ;;
        --again)        again=1 ;;
        *)              die "$usage" ;;
    esac
done
[ -n "$stage" ] || die "$usage"

dest=$BACKUP_ROOT/$stage
if [ -e "$dest" ]; then
    (( again )) || die "$dest already exists and is kept as it is. Use --again to save another copy next to it."
    dest=$dest-$(date +%Y%m%d-%H%M%S)
fi
mkdir -p "$dest" || die "cannot create $dest"
note "Saving to $dest"

save() {    # save FILE COMMAND...: store COMMAND's output in FILE
    local f=$1
    shift
    if ! "$@" > "$dest/$f" 2>/dev/null < /dev/null; then
        printf '(command failed or not available: %s)\n' "$*" >> "$dest/$f"
    fi
}

keep() {    # keep PATH NAME: copy a file or folder, if it exists
    [ -e "$1" ] || return 0
    cp -a "$1" "$dest/$2" || warn "could not copy $1"
}

units_state() {
    local u
    for u in "${PRESET_UNITS[@]}" "${SESSION_DAEMONS[@]}"; do
        unit_installed "$u" || continue
        printf '%-32s enabled=%-16s active=%s\n' "$u" \
            "$(systemctl is-enabled "$u" 2>/dev/null)" "$(systemctl is-active "$u" 2>/dev/null)"
    done | sort -u
}

# Boot configuration
save proc-cmdline.txt       cat /proc/cmdline
save grubby-info-all.txt    grubby --info=ALL
save grubenv.txt            grub2-editenv list
keep /boot/loader/entries   loader-entries
keep /etc/default/grub      etc-default-grub
keep /etc/kernel/cmdline    etc-kernel-cmdline

# Files earlier attempts touched
keep /etc/sysctl.d          sysctl.d
keep /etc/fstab             fstab
keep /etc/tuned             tuned
keep "$ZRAM_CONF"           zram-generator.conf

# Services
save unit-files.txt         systemctl list-unit-files --type=service,timer --no-pager
save timers.txt             systemctl list-timers --all --no-pager
save units-of-interest.txt  units_state
save tuned-active.txt       tuned-adm active

# System snapshot
save os-release.txt         cat /etc/os-release
save uname.txt              uname -a
save kernels.txt            rpm -q kernel-core
save firmware.txt           bios_info
save lscpu.txt              lscpu
save numa.txt               grep -s . "$NODE_SYS"/node[0-9]*/cpulist
save cpufreq.txt            grep -rs . "$CPU_SYS/cpufreq"
save cpuidle.txt            grep -s . "$CPU_SYS"/cpu[0-9]*/cpuidle/state[0-9]*/name "$CPU_SYS"/cpu[0-9]*/cpuidle/state[0-9]*/disable
save uncore.txt             grep -rs . "$UNCORE_SYS"
save vulnerabilities.txt    grep -s . "$CPU_SYS"/vulnerabilities/*
save swap.txt               swapon --show
save sysctl-a.txt           sysctl -a

{
    echo "stage:   ${dest##*/}"
    echo "created: $(date -Is)"
    echo "host:    $(hostname)"
    echo "account: $TARGET_USER"
    echo
    (cd "$dest" && find . -type f ! -name MANIFEST.txt -print0 | sort -z | xargs -0 -r sha256sum)
} > "$dest/MANIFEST.txt"

chown -R "$TARGET_USER": "$BACKUP_ROOT"
tar -czf "$BACKUP_ARCHIVE" -C "$(dirname "$BACKUP_ROOT")" "$(basename "$BACKUP_ROOT")" \
    || die "could not create $BACKUP_ARCHIVE"
chown "$TARGET_USER": "$BACKUP_ARCHIVE"

section "Saved"
pass "$dest ($(find "$dest" -type f | wc -l) files, list and checksums in MANIFEST.txt)"
pass "the whole backup folder is packed into $BACKUP_ARCHIVE"
note "\nCopy $BACKUP_ARCHIVE off this machine now (USB stick or your workstation)."
note "A backup kept only on a machine that no longer boots can't help."
summary
```

## scripts/20-cleanup.sh

```bash
#!/bin/bash
#
# 20-cleanup.sh - remove the persistent changes earlier attempts made (step 2).
#
# Looks for each one and undoes what it finds:
#   1. tuned profile "benchmark": switches tuned back to its recommended
#      profile, then deletes the custom profile
#   2. /etc/sysctl.d/99-perf.conf and 99-bench.conf
#   3. the empty /etc/systemd/zram-generator.conf that turned zram swap off
#   4. commented-out swap lines in /etc/fstab: only reported (edit by hand)
#   5. tuned, irqbalance and the dnf-makecache/fstrim/plocate timers: back to
#      Fedora's default enabled/disabled state (systemctl preset)
#   6. the kernel parameters earlier versions of the guide added
#
# Without --apply it only shows what it would do. Nothing takes effect until
# the reboot in step 4.
#
# Usage: sudo ./scripts/20-cleanup.sh [--apply]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
for a in "$@"; do
    case $a in --apply) APPLY=1 ;; *) die "usage: sudo $0 [--apply]" ;; esac
done
banner_dry_run

section "1. tuned"
if ! command -v tuned-adm >/dev/null; then
    pass "tuned is not installed"
else
    active=$(tuned_active)
    dirs=()
    for d in "${OLD_TUNED_DIRS[@]}"; do [ -e "$d" ] && dirs+=("$d"); done
    if [ "$active" != "$OLD_TUNED_PROFILE" ] && (( ${#dirs[@]} == 0 )); then
        pass "active profile '${active:-none}'; no custom '$OLD_TUNED_PROFILE' profile"
    else
        if [ "$active" = "$OLD_TUNED_PROFILE" ]; then
            [ "$(systemctl is-enabled tuned.service 2>/dev/null)" = masked-runtime ] \
                && die "tuned is masked until the next boot (benchctl apply ran). Reboot, then run this again."
            recommended=$(tuned-adm recommend 2>/dev/null)
            [ -n "$recommended" ] || die "tuned-adm recommend returned no profile"
            info "active profile '$active' will become '$recommended' (tuned's recommendation)"
            systemctl is-active --quiet tuned.service || act systemctl start tuned.service
            act tuned-adm profile "$recommended"
        fi
        for d in "${dirs[@]}"; do act rm -rf -- "$d"; done
    fi
    info "if you installed tuned only for this project, you can remove it instead: sudo dnf remove tuned"
fi

section "2. sysctl files"
found=0
for f in "${OLD_SYSCTL_FILES[@]}"; do
    [ -e "$f" ] || continue
    found=1
    info "$f sets: $(grep -v '^[[:space:]]*#' "$f" | grep . | paste -sd';')"
    act rm -f -- "$f"
done
(( found )) || pass "none present"

section "3. zram swap"
if [ ! -e "$ZRAM_CONF" ]; then
    pass "no $ZRAM_CONF: Fedora's default zram swap applies"
elif [ ! -s "$ZRAM_CONF" ]; then
    act rm -f -- "$ZRAM_CONF"
else
    info "$ZRAM_CONF has content, so these steps didn't create it: left alone"
fi

section "4. /etc/fstab"
lines=$(commented_swap_lines)
if [ -n "$lines" ]; then
    warn "commented-out swap entries at line $lines. If you commented them out for this project, uncomment them: sudoedit /etc/fstab"
else
    pass "no commented-out swap entries"
fi

section "5. services and timers"
for u in "${PRESET_UNITS[@]}"; do
    if ! unit_installed "$u"; then info "$u is not installed"; continue; fi
    state=$(systemctl is-enabled "$u" 2>/dev/null)
    [ "$state" = masked-runtime ] && die "$u is masked until the next boot (benchctl apply ran). Reboot, then run this again."
    info "$u is $state"
    act systemctl preset "$u"
done

section "6. kernel command line"
present=()
for k in "${OLD_ARG_KEYS[@]}"; do
    while IFS=$'\t' read -r _ args; do
        if has_key "$args" "$k"; then present+=("$k"); break; fi
    done < <(grubby_entries)
done
if (( ${#present[@]} )); then
    while IFS=$'\t' read -r kernel args; do
        t=$(tokens_with_keys "$args" "${OLD_ARG_KEYS[@]}")
        [ -n "$t" ] && info "${kernel##*/}: $t"
    done < <(grubby_entries)
    act grubby --update-kernel=ALL --remove-args="${present[*]}"
    info "step 5 adds the agreed parameters back; the running kernel keeps its own until the reboot"
else
    pass "no benchmark parameters in any boot entry"
fi

if (( ! APPLY )); then
    note "\nRun again with --apply to make these changes."
    exit 0
fi

section "Check"
if command -v tuned-adm >/dev/null; then
    a=$(tuned_active)
    if [ "$a" != "$OLD_TUNED_PROFILE" ]; then pass "tuned profile: ${a:-none}"; else fail "tuned profile is still '$a'"; fi
fi
left=0
for f in "${OLD_SYSCTL_FILES[@]}" "${OLD_TUNED_DIRS[@]}"; do
    if [ -e "$f" ]; then fail "$f still exists"; left=1; fi
done
if [ -f "$ZRAM_CONF" ] && [ ! -s "$ZRAM_CONF" ]; then fail "$ZRAM_CONF still exists"; left=1; fi
(( left )) || pass "no leftover files"
for u in irqbalance.service dnf-makecache.timer fstrim.timer plocate-updatedb.timer; do
    unit_installed "$u" || continue
    s=$(systemctl is-enabled "$u" 2>/dev/null)
    if [ "$s" = enabled ]; then pass "$u: enabled"; else warn "$u: $s (Fedora normally enables it)"; fi
done
left=""
while IFS=$'\t' read -r _ args; do
    left+=$(tokens_with_keys "$args" "${OLD_ARG_KEYS[@]}")
done < <(grubby_entries)
if [ -z "$left" ]; then pass "boot entries: no benchmark parameters"; else fail "boot entries still contain: $left"; fi
note "\nNothing above takes effect until the reboot in step 4."
summary
```

## scripts/30-install.sh

```bash
#!/bin/bash
#
# 30-install.sh - install the tools and benchctl (step 3).
#
# Installs whichever of numactl, perf, kernel-tools (turbostat) and hyperfine
# are missing, and copies benchctl.sh from this folder to
# /usr/local/sbin/benchctl. Records the packages it installed in
# ~/bench-backup/installed-packages.txt, so 90-remove-tools.sh can remove
# exactly those. Without --apply it only shows what it would do.
#
# Usage: sudo ./scripts/30-install.sh [--apply]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
for a in "$@"; do
    case $a in --apply) APPLY=1 ;; *) die "usage: sudo $0 [--apply]" ;; esac
done
banner_dry_run
record=$BACKUP_ROOT/installed-packages.txt

section "Packages"
missing=()
for p in "${PACKAGES[@]}"; do
    if rpm -q "$p" >/dev/null 2>&1; then pass "$(rpm -q "$p")"; else missing+=("$p"); fi
done
if (( ${#missing[@]} )); then
    act dnf install -y "${missing[@]}"
    if (( APPLY )); then
        mkdir -p "$BACKUP_ROOT"
        printf '%s\n' "${missing[@]}" >> "$record"
        chown -R "$TARGET_USER": "$BACKUP_ROOT"
    fi
    info "without access to the Fedora repositories: download the RPMs on another Fedora $EXPECTED_FEDORA machine, copy them here and run  sudo dnf install ./*.rpm"
fi

section "benchctl"
src=$BUNDLE_DIR/benchctl.sh
[ -f "$src" ] || die "$src not found"
if [ -f "$BENCHCTL_DEST" ] && cmp -s "$src" "$BENCHCTL_DEST"; then
    pass "$BENCHCTL_DEST is the same as this folder's benchctl.sh"
else
    [ -f "$BENCHCTL_DEST" ] && info "$BENCHCTL_DEST differs from this folder's benchctl.sh and will be replaced"
    act install -m 755 -o root -g root "$src" "$BENCHCTL_DEST"
fi

if (( ! APPLY )); then
    note "\nRun again with --apply to make these changes."
    exit 0
fi

section "Check"
for p in "${PACKAGES[@]}"; do
    if rpm -q "$p" >/dev/null 2>&1; then pass "$p installed"; else fail "$p is not installed"; fi
done
for c in numactl perf turbostat hyperfine; do
    if command -v "$c" >/dev/null; then pass "$c found"; else fail "$c not found"; fi
done
if cmp -s "$src" "$BENCHCTL_DEST"; then pass "$BENCHCTL_DEST installed"; else fail "$BENCHCTL_DEST differs"; fi
if "$BENCHCTL_DEST" --help >/dev/null 2>&1; then pass "benchctl runs"; else fail "benchctl --help failed"; fi
summary
```

## scripts/40-check-after-bios.sh

```bash
#!/bin/bash
#
# 40-check-after-bios.sh - checks after reboot 1 (step 4).
#
# Confirms the BIOS settings from step 4 took effect, as far as Linux can see
# them, and that the step 2 cleanup is active. Changes nothing, except that it
# loads the intel_uncore_frequency driver to read the uncore range.
#
# Usage: sudo ./scripts/40-check-after-bios.sh

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root

section "BIOS: CPU Power Management = OS DBPM"
if [ -r "$CPU_SYS/cpu0/cpufreq/scaling_driver" ]; then
    drv=$(<"$CPU_SYS/cpu0/cpufreq/scaling_driver")
    if [ "$drv" = intel_pstate ]; then pass "frequency driver: $drv"
    else warn "frequency driver: $drv (intel_pstate expected; benchctl still works)"; fi
    check_eq "highest core frequency, kHz" "$(<"$CPU_SYS/cpu0/cpufreq/cpuinfo_max_freq")" "$BASE_KHZ" warn
    lo=$(<"$CPU_SYS/cpu0/cpufreq/cpuinfo_min_freq")
    if (( lo < BASE_KHZ )); then pass "lowest core frequency: $(( lo / 1000 )) MHz"
    else fail "lowest core frequency is $(( lo / 1000 )) MHz: no range to pin"; fi
    [ -r "$CPU_SYS/intel_pstate/status" ] && info "intel_pstate mode: $(<"$CPU_SYS/intel_pstate/status")"
else
    fail "no frequency driver: set CPU Power Management to OS DBPM"
fi

section "BIOS: Uncore Frequency = Dynamic"
[ -d "$UNCORE_SYS" ] || modprobe -q intel_uncore_frequency 2>/dev/null
doms=( "$UNCORE_SYS"/package_*_die_* )
if (( ${#doms[@]} == 0 )); then
    fail "intel_uncore_frequency is not available: benchctl can't pin the uncore"
else
    check_eq "uncore domains" "${#doms[@]}" 2
    for d in "${doms[@]}"; do
        lo=$(<"$d/initial_min_freq_khz"); hi=$(<"$d/initial_max_freq_khz")
        if (( lo < hi )); then pass "${d##*/}: range $(( lo / 1000 ))-$(( hi / 1000 )) MHz"
        else fail "${d##*/}: fixed at $(( hi / 1000 )) MHz: set Uncore Frequency to Dynamic"; fi
    done
fi

section "BIOS: Monitor/Mwait = Enabled, C States = Enabled"
idle=$(cat "$CPU_SYS/cpuidle/current_driver" 2>/dev/null || echo none)
case $idle in
    intel_idle) pass "idle driver: intel_idle" ;;
    acpi_idle)  warn "idle driver: acpi_idle (intel_idle needs Monitor/Mwait enabled)" ;;
    *)          fail "idle driver: $idle" ;;
esac
states=$(cat "$CPU_SYS"/cpu0/cpuidle/state[0-9]*/name 2>/dev/null | paste -sd' ')
info "idle states offered: ${states:-none}"
if [[ " $states " == *" C6 "* ]]; then pass "C6 offered: C States enabled"
else warn "no C6: C States may be disabled in the BIOS (fine for benchmarks; the machine won't save power between sessions)"; fi

section "BIOS: Node Interleaving = Disabled"
check_cpus "node $HK_NODE CPUs" "$(node_cpus "$HK_NODE")" "$HK_CPUS"
check_cpus "node $BENCH_NODE CPUs" "$(node_cpus "$BENCH_NODE")" "$BENCH_CPUS"

section "BIOS: PCI ASPM L1 Link Power Management = Disabled"
if command -v lspci >/dev/null; then
    on=$(lspci -vv 2>/dev/null \
         | awk '/^[0-9a-f]/ {dev = $1} /LnkCtl:.*ASPM L/ {print dev}' | sort -u | paste -sd' ')
    if [ -z "$on" ]; then pass "no PCIe link has ASPM enabled"
    else warn "ASPM is enabled on the links of: $on"; fi
else
    info "lspci not installed: skipped (sudo dnf install pciutils)"
fi
info "CPU Interconnect Bus Link Power Management and Memory Patrol Scrub can't be checked from Linux"

section "BIOS version"
cur=$(bios_version)
info "BIOS $cur"
saved=$BACKUP_ROOT/1-original/firmware.txt
if [ -n "$cur" ] && [ -r "$saved" ]; then
    if grep -qF -- "$cur" "$saved"; then pass "same BIOS version as in backup B1"
    else warn "BIOS version differs from backup B1 ($(<"$saved"))"; fi
fi

section "Step 2 cleanup is active"
cmd=$(</proc/cmdline)
old=$(tokens_with_keys "$cmd" "${OLD_ARG_KEYS[@]}")
if [ -z "$old" ]; then pass "running kernel has none of the benchmark parameters"
else fail "running kernel still has: $old (did 20-cleanup.sh run with --apply?)"; fi
p=$(sysctl -n kernel.perf_event_paranoid 2>/dev/null)
if [ "$p" != -1 ]; then pass "perf_event_paranoid=$p (no leftover sysctl file)"
else fail "perf_event_paranoid=-1 at boot: a sysctl file from an earlier attempt is still active"; fi
if swapon --noheadings --show=NAME | grep -q zram; then pass "zram swap is back"
else warn "no zram swap active (benchctl turns swap off for each session anyway)"; fi
if command -v tuned-adm >/dev/null; then
    a=$(tuned_active)
    if [ "$a" != "$OLD_TUNED_PROFILE" ]; then pass "tuned profile: ${a:-none}"
    else fail "tuned profile is still '$a'"; fi
fi
if unit_installed irqbalance.service; then
    check_eq "irqbalance" "$(systemctl is-active irqbalance.service 2>/dev/null)" active warn
fi
summary
```

## scripts/50-kernel-cmdline.sh

```bash
#!/bin/bash
#
# 50-kernel-cmdline.sh - add the agreed kernel parameters (step 5).
#
# Takes backup B3 first (10-backup.sh before-cmdline) if it doesn't exist yet,
# then sets these parameters on every boot entry:
#   mitigations=off isolcpus=managed_irq,1,3,5,7,9,11 rcu_nocbs=1,3,5,7,9,11 tsc=reliable
# and checks the result. --show-grub-menu also keeps the GRUB menu visible at
# every boot, which makes recovery (R1) easier. Without --apply it only shows
# what it would do. Reboot afterwards, with the console open.
#
# Usage: sudo ./scripts/50-kernel-cmdline.sh [--apply] [--show-grub-menu]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
show_menu=0
for a in "$@"; do
    case $a in
        --apply)          APPLY=1 ;;
        --show-grub-menu) show_menu=1 ;;
        *)                die "usage: sudo $0 [--apply] [--show-grub-menu]" ;;
    esac
done
banner_dry_run

section "Backup B3"
if [ -d "$BACKUP_ROOT/2-before-cmdline" ]; then
    pass "$BACKUP_ROOT/2-before-cmdline exists"
elif (( APPLY )); then
    "$BUNDLE_DIR/scripts/10-backup.sh" before-cmdline || die "the backup failed: nothing was changed"
else
    info "would run: scripts/10-backup.sh before-cmdline"
fi

section "Boot entries now"
while IFS=$'\t' read -r kernel args; do info "${kernel##*/}: $args"; done < <(grubby_entries)

section "Change"
(( show_menu )) && act grub2-editenv - unset menu_auto_hide
act grubby --update-kernel=ALL --remove-args="${KERNEL_ARG_KEYS[*]}"
act grubby --update-kernel=ALL --args="${KERNEL_ARGS[*]}"

if (( ! APPLY )); then
    note "\nRun again with --apply (add --show-grub-menu to keep the GRUB menu visible at every boot)."
    exit 0
fi

section "Check"
check_boot_entries
check_future_kernels
if grub2-editenv list 2>/dev/null | grep -q '^menu_auto_hide=1'; then
    info "the GRUB menu stays hidden; hold Shift or press F8 during boot to show it"
else
    pass "the GRUB menu shows at every boot"
fi
note "\nNext: reboot with the console open (sudo systemctl reboot)."
note "If it doesn't boot, follow R1 in README.md. After the boot: sudo ./scripts/60-check-after-kernel.sh"
summary
```

## scripts/60-check-after-kernel.sh

```bash
#!/bin/bash
#
# 60-check-after-kernel.sh - checks after reboot 2 (step 5).
#
# Confirms the running kernel has the agreed parameters, that they have their
# effect, and that every boot entry will keep them. Changes nothing.
#
# Usage: sudo ./scripts/60-check-after-kernel.sh

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root

section "Running kernel $(uname -r)"
cmd=$(</proc/cmdline)
for t in "${KERNEL_ARGS[@]}"; do
    if has_token "$cmd" "$t"; then pass "$t"
    else fail "$t is missing (did the machine boot the updated entry?)"; fi
done
for k in "${OLD_ARG_KEYS[@]}"; do
    case " ${KERNEL_ARG_KEYS[*]} " in *" $k "*) continue ;; esac
    has_key "$cmd" "$k" && fail "parameter from an earlier attempt is still active: $(tokens_with_keys "$cmd" "$k")"
done

section "Effects"
check_eq "clocksource" "$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)" tsc
nocb=""
for c in $(expand_cpulist "$BENCH_CPUS"); do
    pgrep -x "rcuo[ps]/$c" >/dev/null || nocb+=" $c"
done
if [ -z "$nocb" ]; then pass "RCU callbacks offloaded from CPUs $BENCH_CPUS"
else warn "no RCU offload thread found for CPUs:$nocb"; fi
mitigated="" vulnerable=0
for f in "$CPU_SYS"/vulnerabilities/*; do
    v=$(<"$f")
    case $v in
        Mitigation*) mitigated+=" ${f##*/}" ;;
        Vulnerable*) vulnerable=$(( vulnerable + 1 )) ;;
    esac
done
if [ -z "$mitigated" ]; then pass "no kernel mitigations active ($vulnerable reported as Vulnerable)"
else warn "still mitigated:$mitigated (enforced by microcode or firmware; mitigations=off can't turn these off)"; fi

section "Future boots"
check_boot_entries
check_future_kernels

note "\nNext: sudo ./scripts/10-backup.sh working"
summary
```

## scripts/70-check-session.sh

```bash
#!/bin/bash
#
# 70-check-session.sh - checks after every 'sudo benchctl apply' (step 6).
#
# Confirms that every setting benchctl applies is in place with its expected
# value: clocks, idle states, sysctls, memory, daemons and timers, where
# systemd, the kernel and interrupts may run, thermal throttling, and that
# perf and 'benchctl run' work for your account. Without a mode it works out
# which one benchctl applied.
#
# It changes nothing, with two exceptions. It keeps the throttle counter in
# /run/bench-setup to compare with on the next check. Its last check runs a
# tiny command through 'benchctl run' as you, which moves your other processes
# off node 1 just as every benchmark run does.
#
# Usage: sudo ./scripts/70-check-session.sh [lowest|base]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
mode=${1:-}
case $mode in ""|lowest|base) ;; *) die "usage: sudo $0 [lowest|base]" ;; esac

section "Kernel command line"
cmd=$(</proc/cmdline)
missing=""
for t in "${KERNEL_ARGS[@]}"; do has_token "$cmd" "$t" || missing+=" $t"; done
if [ -z "$missing" ]; then pass "all agreed parameters active"; else fail "missing:$missing (see R5)"; fi
check_eq "clocksource" "$(cat /sys/devices/system/clocksource/clocksource0/current_clocksource 2>/dev/null)" tsc

section "Core clocks"
pol0=$CPU_SYS/cpufreq/policy0
want=""
if [ ! -d "$pol0" ]; then
    fail "no cpufreq driver (BIOS: CPU Power Management = OS DBPM)"
else
    lo=$(<"$pol0/cpuinfo_min_freq"); hi=$(<"$pol0/cpuinfo_max_freq")
    if [ -z "$mode" ]; then
        cur=$(<"$pol0/scaling_max_freq")
        if [ "$cur" = "$lo" ]; then mode=lowest; elif [ "$cur" = "$hi" ]; then mode=base; fi
        info "clock mode found: ${mode:-none, so benchctl apply has probably not run}"
    fi
    case $mode in lowest) want=$lo ;; base) want=$hi ;; esac
    if [ -z "$want" ]; then
        fail "core clocks match neither mode"
    else
        bad="" off=""
        for p in "$CPU_SYS"/cpufreq/policy[0-9]*; do
            c=${p##*policy}
            g=$(<"$p/scaling_governor"); mn=$(<"$p/scaling_min_freq"); mx=$(<"$p/scaling_max_freq")
            [ "$g" = performance ] && [ "$mn" = "$want" ] && [ "$mx" = "$want" ] || bad+=" cpu$c($g $mn-$mx)"
            f=$(<"$p/scaling_cur_freq")
            (( f * 100 < want * 95 || f * 100 > want * 105 )) && off+=" cpu$c=$(( f / 1000 ))"
        done
        if [ -z "$bad" ]; then pass "every CPU: governor performance, pinned at $(( want / 1000 )) MHz ($mode)"
        else fail "not pinned at $(( want / 1000 )) MHz:$bad"; fi
        if [ -z "$off" ]; then pass "measured frequency within 5% on every CPU"
        else warn "measured frequency more than 5% off (MHz):$off"; fi
    fi
    bad=""
    for f in "$CPU_SYS"/cpu[0-9]*/power/energy_perf_bias; do
        v=$(<"$f"); [ "$v" = 0 ] || bad+=" ${f#"$CPU_SYS"/}=$v"
    done
    if [ -z "$bad" ]; then pass "energy/performance bias 0 (performance) on every CPU"; else fail "energy bias:$bad"; fi
    [ -r "$CPU_SYS/intel_pstate/max_perf_pct" ] && check_eq "intel_pstate max_perf_pct" "$(<"$CPU_SYS/intel_pstate/max_perf_pct")" 100
fi

section "Uncore clocks"
doms=( "$UNCORE_SYS"/package_*_die_* )
(( ${#doms[@]} )) || fail "intel_uncore_frequency not loaded"
for d in "${doms[@]}"; do
    ilo=$(<"$d/initial_min_freq_khz"); ihi=$(<"$d/initial_max_freq_khz")
    case $mode in lowest) uw=$ilo ;; base) uw=$ihi ;; *) uw="" ;; esac
    uw=${UNCORE_KHZ:-$uw}
    mn=$(<"$d/min_freq_khz"); mx=$(<"$d/max_freq_khz")
    if [ -n "$uw" ] && [ "$mn" = "$uw" ] && [ "$mx" = "$uw" ]; then
        pass "${d##*/}: pinned at $(( uw / 1000 )) MHz"
    else
        fail "${d##*/}: limits $(( mn / 1000 ))-$(( mx / 1000 )) MHz, expected ${uw:+$(( uw / 1000 ))} pinned"
    fi
    if [ -n "$uw" ] && [ -r "$d/current_freq_khz" ]; then
        cur=$(<"$d/current_freq_khz")
        if [ "$cur" = "$uw" ]; then pass "${d##*/}: running at $(( cur / 1000 )) MHz"
        else warn "${d##*/}: running at $(( cur / 1000 )) MHz (power limit?)"; fi
    fi
done

section "Idle states"
bad="" n=0
for cpu in $(expand_cpulist "$(<"$CPU_SYS/online")"); do
    n=$(( n + 1 ))
    for s in "$CPU_SYS/cpu$cpu"/cpuidle/state[0-9]*; do
        name=$(<"$s/name"); dis=$(<"$s/disable")
        case $name in
            POLL|C1|C1_ACPI) [ "$dis" = 0 ] || bad+=" cpu$cpu:$name=off" ;;
            *)               [ "$dis" = 1 ] || bad+=" cpu$cpu:$name=on" ;;
        esac
    done
done
if [ -z "$bad" ]; then pass "all $n CPUs: only POLL and C1 allowed"; else fail "wrong idle states:$bad"; fi

section "Sysctls"
for kv in "${SESSION_SYSCTLS[@]}"; do
    check_eq "${kv%%=*}" "$(sysctl -n "${kv%%=*}" 2>/dev/null)" "${kv#*=}"
done

section "Memory"
thp() { sed 's/.*\[\(.*\)\].*/\1/' "$1" 2>/dev/null; }
check_eq "transparent huge pages" "$(thp /sys/kernel/mm/transparent_hugepage/enabled)" never
check_eq "transparent huge pages defrag" "$(thp /sys/kernel/mm/transparent_hugepage/defrag)" never
[ -r /sys/kernel/mm/ksm/run ] && check_eq "KSM" "$(</sys/kernel/mm/ksm/run)" 0
check_eq "active swap devices" "$(swapon --noheadings --show=NAME | wc -l)" 0

section "Daemons and timers"
for u in "${SESSION_DAEMONS[@]}"; do
    unit_installed "$u" || continue
    a=$(systemctl is-active "$u" 2>/dev/null); e=$(systemctl is-enabled "$u" 2>/dev/null)
    if [ "$a" != active ] && [ "$e" = masked-runtime ]; then pass "$u: $a, $e"
    else fail "$u: $a, $e (expected stopped and masked-runtime)"; fi
done
mapfile -t timers < <(systemctl list-units --type=timer --state=active --no-legend --plain 2>/dev/null | awk '{print $1}')
if (( ${#timers[@]} == 0 )); then pass "no active timers"; else warn "active timers: ${timers[*]}"; fi

section "Where systemd may run things"
while read -r u; do
    cpus=$(systemctl show -P EffectiveCPUs "$u" 2>/dev/null)
    mems=$(systemctl show -P EffectiveMemoryNodes "$u" 2>/dev/null)
    if [ "$u" = user.slice ] || [ "$u" = "user-$TARGET_UID.slice" ]; then
        if [ -z "$cpus" ] || contains_cpus "$cpus" "$BENCH_CPUS"; then
            pass "$u: open to node $BENCH_NODE (CPUs ${cpus:-all})"
        else
            fail "$u: CPUs $cpus, so benchctl run can't use node $BENCH_NODE (run sudo benchctl apply from $TARGET_USER)"
        fi
    elif same_cpus "$cpus" "$HK_CPUS" && [ "$mems" = "$HK_NODE" ]; then
        pass "$u: CPUs $HK_CPUS, memory node $HK_NODE"
    else
        fail "$u: CPUs '${cpus:-all}', memory nodes '${mems:-all}' (expected $HK_CPUS and $HK_NODE)"
    fi
done < <(top_units)

section "Kernel threads, workqueues, interrupts"
check_cpus "unbound workqueue CPUs" "$(mask_to_list "$(</sys/devices/virtual/workqueue/cpumask)")" "$HK_CPUS"
check_cpus "default IRQ affinity" "$(mask_to_list "$(</proc/irq/default_smp_affinity)")" "$HK_CPUS"
movable=() rescuers=0
for dir in /proc/[0-9]*; do
    pid=${dir#/proc/}
    read_status "$pid" || continue
    is_kthread "$pid" || continue
    [[ $P_ALLOWED == *[-,]* ]] || continue          # per-CPU threads belong where they are
    [ "$P_ALLOWED" = "$HK_CPUS" ] && continue
    overlaps_cpus "$P_ALLOWED" "$BENCH_CPUS" || continue
    if [[ $P_NAME == kworker/R-* ]]; then rescuers=$(( rescuers + 1 )); else movable+=("$P_NAME"); fi
done
if (( ${#movable[@]} == 0 )); then pass "no movable kernel thread is allowed on node $BENCH_NODE"
else warn "${#movable[@]} kernel threads may run on node $BENCH_NODE: $(names_summary "${movable[@]}")"; fi
(( rescuers )) && info "$rescuers workqueue rescuer threads (kworker/R-*) keep their affinity; they only run under memory pressure"
irqs=()
for d in /proc/irq/[0-9]*; do
    eff=$(cat "$d/effective_affinity_list" 2>/dev/null)
    [ -n "$eff" ] && overlaps_cpus "$eff" "$BENCH_CPUS" || continue
    handlers=()
    for s in "$d"/*/; do s=${s%/}; handlers+=("${s##*/}"); done
    irqs+=("${d##*/}(${handlers[*]:-?})")
done
if (( ${#irqs[@]} == 0 )); then pass "no interrupt can fire on node $BENCH_NODE"
else warn "interrupts that can fire on node $BENCH_NODE: ${irqs[*]} (storage queue interrupts are expected; they stay idle unless node $BENCH_NODE does disk I/O)"; fi

section "Processes"
my_session=$(session_of $$)
others=() mine=0
for dir in /proc/[0-9]*; do
    pid=${dir#/proc/}
    read_status "$pid" || continue
    is_kthread "$pid" && continue
    [[ $P_ALLOWED == *[-,]* ]] || continue
    [ "$P_ALLOWED" = "$HK_CPUS" ] || [ "$P_ALLOWED" = "$BENCH_CPUS" ] && continue
    overlaps_cpus "$P_ALLOWED" "$HK_CPUS" && overlaps_cpus "$P_ALLOWED" "$BENCH_CPUS" || continue
    [ "$(session_of "$pid")" = "$my_session" ] && continue     # this check itself
    if [ "$P_UID" = "$TARGET_UID" ]; then mine=$(( mine + 1 )); else others+=("$P_NAME"); fi
done
if (( ${#others[@]} == 0 )); then pass "no other process may run on node $BENCH_NODE"
else warn "${#others[@]} processes benchctl run can't move may run on node $BENCH_NODE: $(names_summary "${others[@]}"). Run sudo benchctl apply again to move them."; fi
(( mine )) && info "$mine of your processes may run on node $BENCH_NODE until the next benchctl run moves them"

section "Thermal throttling"
total=0
for f in "$CPU_SYS"/cpu[0-9]*/thermal_throttle/{core,package}_throttle_count; do
    total=$(( total + $(<"$f") ))
done
state=/run/bench-setup/throttle-count
if [ -r "$state" ]; then
    prev=$(<"$state")
    if (( total == prev )); then pass "no throttling since the last check (counter $total)"
    else fail "throttle counter rose from $prev to $total since the last check: runs made since then are invalid"; fi
else
    pass "counter $total (first check since boot; the next check compares against it)"
fi
mkdir -p /run/bench-setup && echo "$total" > "$state"

section "Running as $TARGET_USER"
if [ "$TARGET_USER" = root ]; then
    info "skipped: run this with sudo from your benchmark account"
else
    if command -v perf >/dev/null; then
        out=$(sudo -u "$TARGET_USER" perf stat -x, -e cycles -- true 2>&1)
        if grep -qE '^[0-9]+,[^,]*,cycles' <<< "$out"; then pass "perf counts cycles as $TARGET_USER"
        else fail "perf stat failed as $TARGET_USER: $(head -2 <<< "$out" | paste -sd' ')"; fi
        if perf list metricgroups 2>/dev/null | grep -q TopdownL1; then pass "TopdownL1 metrics available"
        else warn "perf lists no TopdownL1 metric group"; fi
    else
        fail "perf is not installed (step 3)"
    fi
    if [ -x "$BENCHCTL_DEST" ]; then
        out=$(sudo -u "$TARGET_USER" "$BENCHCTL_DEST" run -- sh -c \
              'grep -E "^(Cpus|Mems)_allowed_list" /proc/self/status; cat /proc/self/personality' 2>/dev/null)
        check_cpus "benchctl run: CPUs" "$(awk '/^Cpus_allowed_list/ {print $2}' <<< "$out")" "$BENCH_CPUS"
        check_eq "benchctl run: memory nodes" "$(awk '/^Mems_allowed_list/ {print $2}' <<< "$out")" "$BENCH_NODE"
        check_eq "benchctl run: personality (00040000 = ASLR off)" "$(tail -1 <<< "$out")" 00040000
    else
        fail "$BENCHCTL_DEST is not installed (step 3)"
    fi
fi
summary
```

## scripts/80-revert-kernel.sh

```bash
#!/bin/bash
#
# 80-revert-kernel.sh - remove the agreed kernel parameters (recovery R2, step 8).
#
# Removes mitigations=, isolcpus=, rcu_nocbs= and tsc= from every boot entry.
# Hides the GRUB menu again if it was hidden in backup B3. With
# --restore-files it also puts /etc/default/grub and /etc/kernel/cmdline back
# from backup B3 when they still differ afterwards. Without --apply it only
# shows what it would do. Reboot afterwards.
#
# Usage: sudo ./scripts/80-revert-kernel.sh [--apply] [--restore-files]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
restore=0
for a in "$@"; do
    case $a in
        --apply)         APPLY=1 ;;
        --restore-files) restore=1 ;;
        *)               die "usage: sudo $0 [--apply] [--restore-files]" ;;
    esac
done
banner_dry_run
b3=$BACKUP_ROOT/2-before-cmdline

section "Boot entries"
found=0
while IFS=$'\t' read -r kernel args; do
    t=$(tokens_with_keys "$args" "${KERNEL_ARG_KEYS[@]}")
    if [ -n "$t" ]; then info "${kernel##*/}: $t"; found=1; fi
done < <(grubby_entries)
if (( found )); then act grubby --update-kernel=ALL --remove-args="${KERNEL_ARG_KEYS[*]}"
else pass "no boot entry has the parameters"; fi

section "GRUB menu"
if [ ! -r "$b3/grubenv.txt" ]; then
    info "backup B3 not found: GRUB menu setting left as it is"
elif grep -q '^menu_auto_hide=1' "$b3/grubenv.txt" \
     && ! grub2-editenv list 2>/dev/null | grep -q '^menu_auto_hide=1'; then
    act grub2-editenv - set menu_auto_hide=1
else
    pass "as in backup B3"
fi

section "Configuration files compared with backup B3"
if [ ! -d "$b3" ]; then
    warn "backup B3 not found in $b3: nothing to compare"
elif (( ! APPLY )); then
    info "with --apply, /etc/default/grub and /etc/kernel/cmdline are compared after the parameters are removed"
else
    for pair in /etc/default/grub:etc-default-grub /etc/kernel/cmdline:etc-kernel-cmdline; do
        live=${pair%%:*} saved=$b3/${pair#*:}
        [ -e "$saved" ] || continue
        if cmp -s "$live" "$saved"; then
            pass "$live matches backup B3"
        elif (( restore )); then
            act cp -- "$saved" "$live"
            act restorecon "$live"
        else
            warn "$live differs from backup B3 (add --restore-files to put the backup back):"
            diff -u "$saved" "$live" | sed 's/^/        /'
        fi
    done
fi

if (( ! APPLY )); then
    note "\nRun again with --apply to make these changes."
    exit 0
fi

section "Check"
left=""
while IFS=$'\t' read -r _ args; do left+=$(tokens_with_keys "$args" "${KERNEL_ARG_KEYS[@]}"); done < <(grubby_entries)
if [ -z "$left" ]; then pass "no boot entry has the parameters"; else fail "still present: $left"; fi
note "\nReboot to start without them: sudo systemctl reboot"
summary
```

## scripts/90-remove-tools.sh

```bash
#!/bin/bash
#
# 90-remove-tools.sh - remove benchctl, and with --packages the packages that
# 30-install.sh installed (step 8). Without --apply it only shows what it
# would do.
#
# Usage: sudo ./scripts/90-remove-tools.sh [--apply] [--packages]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
packages=0
for a in "$@"; do
    case $a in
        --apply)    APPLY=1 ;;
        --packages) packages=1 ;;
        *)          die "usage: sudo $0 [--apply] [--packages]" ;;
    esac
done
banner_dry_run
record=$BACKUP_ROOT/installed-packages.txt

section "benchctl"
if [ -e "$BENCHCTL_DEST" ]; then act rm -f -- "$BENCHCTL_DEST"; else pass "not installed"; fi

section "Packages"
installed=()
[ -s "$record" ] && mapfile -t installed < <(sort -u "$record")
if (( ${#installed[@]} == 0 )); then
    info "30-install.sh recorded no packages in $record: nothing to remove"
elif (( packages )); then
    act dnf remove -y "${installed[@]}"
    act rm -f -- "$record"
else
    info "kept: ${installed[*]} (add --packages to remove them)"
fi

if (( ! APPLY )); then
    note "\nRun again with --apply to make these changes."
    exit 0
fi

section "Check"
if [ -e "$BENCHCTL_DEST" ]; then fail "$BENCHCTL_DEST still exists"; else pass "benchctl removed"; fi
if (( packages )); then
    for p in "${installed[@]}"; do
        if rpm -q "$p" >/dev/null 2>&1; then fail "$p is still installed"; else pass "$p removed"; fi
    done
fi
summary
```

## benchctl.sh

```bash
#!/bin/bash
#
# benchctl - prepare this machine for benchmarking and process-startup profiling.
#
# Every change it makes lasts only until the next reboot. It writes nothing under
# /etc, enables or disables no service, and the systemd changes it makes are
# --runtime ones (kept under /run). A reboot returns the machine to its normal
# state; only the kernel command line, set once with grubby, persists.
#
#   sudo benchctl apply [lowest|base]     apply everything (default clock mode: lowest)
#   sudo benchctl clocks lowest|base      change only the core and uncore clocks
#        benchctl status                  show what is in effect
#        benchctl run [-C FILE]... [-e VAR=VALUE]... [--] COMMAND [ARGS...]
#                                         run COMMAND on the benchmark node (no sudo)
#
# 'apply' confines everything to the housekeeping node except the account that ran
# it with sudo (or BENCH_USER=name). 'run' then needs no privileges: it moves that
# account's other processes off the benchmark node and starts COMMAND there.
#
# Clock modes
#   lowest   cores at their lowest frequency, uncore at its lowest frequency
#   base     cores at 1.9 GHz (base = max on the Bronze 3204), uncore at its maximum
#   UNCORE_KHZ=<kHz> overrides the uncore value in either mode.
#
# run options
#   -C FILE  evict FILE and the shared libraries it loads from the page cache first
#   -e       add VAR=VALUE to COMMAND's otherwise fixed environment
#
# Written for a 2-socket Intel Xeon Bronze 3204 (Cascade Lake: 6 cores per socket,
# no Hyper-Threading, no Turbo Boost). NUMA node 0 does the housekeeping and
# node 1 runs the benchmarks; override with HK_NODE= and BENCH_NODE=.

set -uo pipefail
shopt -s nullglob

HK_NODE=${HK_NODE:-0}
BENCH_NODE=${BENCH_NODE:-1}

CPU_SYS=/sys/devices/system/cpu
NODE_SYS=/sys/devices/system/node
UNCORE_SYS=$CPU_SYS/intel_uncore_frequency

# Daemons that change power or IRQ settings on their own. tuned restores what it
# changed when it stops, so these are stopped before anything else is set.
DAEMONS=(tuned-ppd.service power-profiles-daemon.service tuned.service
         thermald.service irqbalance.service)

SYSCTLS=(
    kernel.perf_event_paranoid=-1        # perf: full access (TMA, system-wide, kernel)
    kernel.kptr_restrict=0               # perf: kernel symbols resolvable
    kernel.perf_cpu_time_max_percent=0   # perf: never lowers the sample rate mid-run
    kernel.perf_event_mlock_kb=16384     # perf: non-root users can use larger buffers (-m)
    kernel.nmi_watchdog=0                # frees the PMU counter the NMI watchdog holds
    kernel.watchdog=0                    # also stops the soft-lockup timer on every CPU
    kernel.numa_balancing=0              # no automatic page migration between nodes
    vm.compaction_proactiveness=0        # no background memory compaction
    vm.zone_reclaim_mode=0               # no node-local reclaim on allocation
)

say()  { echo "benchctl: $*"; }
warn() { echo "benchctl: warning: $*" >&2; }
die()  { echo "benchctl: $*" >&2; exit 1; }

need_root() { [ "$(id -u)" -eq 0 ] || die "this needs root: run it with sudo"; }

check_mode() {
    case ${1:-} in
        lowest|base) ;;
        *) die "clock mode must be 'lowest' or 'base'" ;;
    esac
}

model_name() { awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo; }

unit_exists() { [ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]; }

node_cpus() {
    [ -r "$NODE_SYS/node$1/cpulist" ] || die "NUMA node $1 not found"
    cat "$NODE_SYS/node$1/cpulist"
}

# "0,2,4-6" -> "0 2 4 5 6"
expand_cpulist() {
    local item c out=()
    local -a items
    IFS=, read -ra items <<< "$1"
    for item in "${items[@]}"; do
        if [[ $item == *-* ]]; then
            for (( c = ${item%-*}; c <= ${item#*-}; c++ )); do out+=("$c"); done
        elif [ -n "$item" ]; then
            out+=("$item")
        fi
    done
    echo "${out[*]}"
}

# CPU list -> hex mask in the kernel's format (32-bit groups separated by commas)
cpulist_to_mask() {
    local cpu i possible nwords out=""
    local -a word
    possible=$(<"$CPU_SYS/possible")
    nwords=$(( ${possible##*[-,]} / 32 + 1 ))
    for (( i = 0; i < nwords; i++ )); do word[i]=0; done
    for cpu in $(expand_cpulist "$1"); do
        (( word[cpu / 32] |= 1 << (cpu % 32) ))
    done
    for (( i = nwords - 1; i >= 0; i-- )); do
        out+=$(printf '%08x' "${word[i]}")
        if (( i > 0 )); then out+=,; fi
    done
    echo "$out"
}

# Systemd's top-level slices and scopes, plus each user's slice.
top_units() {
    systemctl list-units --type=slice,scope --state=active --no-legend --plain \
        | awk '{print $1}' | grep -E '^([^-]+|user-[0-9]+)\.(slice|scope)$'
}

check_cmdline() {
    local want cmdline
    cmdline=" $(</proc/cmdline)"
    for want in mitigations=off isolcpus= rcu_nocbs= tsc=reliable; do
        [[ $cmdline == *" $want"* ]] || warn "the kernel command line lacks $want"
    done
}

stop_services() {
    local unit
    local -a timers
    for unit in "${DAEMONS[@]}"; do
        unit_exists "$unit" || continue
        # Runtime mask: nothing can start it again before the next boot.
        systemctl mask --runtime --quiet "$unit" || warn "could not mask $unit"
        if systemctl is-active --quiet "$unit"; then
            systemctl stop "$unit" && say "stopped $unit"
        fi
    done
    # Background jobs: package metadata refresh, fstrim, updatedb, logrotate, RAID checks...
    mapfile -t timers < <(systemctl list-units --type=timer --state=active --no-legend --plain \
                          | awk '{print $1}')
    if (( ${#timers[@]} )); then
        systemctl stop "${timers[@]}" && say "stopped timers: ${timers[*]}"
    fi
}

swap_off() {
    if [ -n "$(swapon --noheadings --show=NAME)" ]; then
        swapoff -a && say "swap off (zram swap comes back at boot)"
    fi
}

set_sysctls() {
    local kv
    for kv in "${SYSCTLS[@]}"; do
        sysctl -q -w "$kv" || warn "could not set $kv"
    done
    say "sysctls set"
}

set_memory() {
    echo never > /sys/kernel/mm/transparent_hugepage/enabled
    echo never > /sys/kernel/mm/transparent_hugepage/defrag
    if [ -w /sys/kernel/mm/ksm/run ]; then echo 0 > /sys/kernel/mm/ksm/run; fi
    say "transparent huge pages and KSM off"
}

limit_cstates() {
    local s
    for s in "$CPU_SYS"/cpu[0-9]*/cpuidle/state[0-9]*; do
        case $(<"$s/name") in
            POLL|C1|C1_ACPI) echo 0 > "$s/disable" ;;
            *)               echo 1 > "$s/disable" ;;
        esac
    done
    say "idle states deeper than C1 disabled on all CPUs"
}

set_core_clocks() {   # $1 = lowest | base
    local p lo hi target=""
    local -a policies=( "$CPU_SYS"/cpufreq/policy[0-9]* )
    if (( ${#policies[@]} == 0 )); then
        warn "no cpufreq driver: core clocks not pinned (BIOS: set CPU Power Management to OS DBPM)"
        return
    fi
    # Undo global intel_pstate limits a tuning daemon may have left behind.
    if [ -d "$CPU_SYS/intel_pstate" ]; then
        echo 100 > "$CPU_SYS/intel_pstate/max_perf_pct"
        echo 0 2>/dev/null > "$CPU_SYS/intel_pstate/min_perf_pct"   # clamped to the lowest allowed
    fi
    for p in "${policies[@]}"; do
        lo=$(<"$p/cpuinfo_min_freq"); hi=$(<"$p/cpuinfo_max_freq")
        if [ "$1" = lowest ]; then target=$lo; else target=$hi; fi
        echo performance > "$p/scaling_governor"
        # Widen the range first, then narrow it, so min <= max holds after every write.
        echo "$lo"     > "$p/scaling_min_freq"
        echo "$target" > "$p/scaling_max_freq"
        echo "$target" > "$p/scaling_min_freq"
    done
    for p in "$CPU_SYS"/cpu[0-9]*/power/energy_perf_bias; do echo 0 > "$p"; done
    say "core clocks pinned at $(( target / 1000 )) MHz on all CPUs"
}

set_uncore_clocks() {   # $1 = lowest | base
    local d lo hi target
    [ -d "$UNCORE_SYS" ] || modprobe -q intel_uncore_frequency
    # Cascade Lake: one domain per socket (package_00_die_00, package_01_die_00).
    local -a doms=( "$UNCORE_SYS"/package_*_die_* )
    if (( ${#doms[@]} == 0 )); then
        warn "intel_uncore_frequency not available: uncore clock left under hardware control"
        return
    fi
    for d in "${doms[@]}"; do
        lo=$(<"$d/initial_min_freq_khz"); hi=$(<"$d/initial_max_freq_khz")
        if [ "$1" = lowest ]; then target=$lo; else target=$hi; fi
        target=${UNCORE_KHZ:-$target}
        if echo "$lo" > "$d/min_freq_khz" && echo "$target" > "$d/max_freq_khz" \
           && echo "$target" > "$d/min_freq_khz"; then
            say "uncore ${d##*/}: pinned at $(( target / 1000 )) MHz (hardware range $(( lo / 1000 ))-$(( hi / 1000 )) MHz)"
        else
            warn "uncore ${d##*/}: could not pin it (BIOS: set Uncore Frequency to Dynamic)"
        fi
    done
}

# Everything systemd manages (services, PID 1, other users) is confined to the
# housekeeping node. The benchmark account's slice, and user.slice above it, keep
# every CPU so that account can start benchmarks on node 1 without sudo.
confine_system() {   # $1 = housekeeping CPUs, $2 = housekeeping node, $3 = benchmark uid
    local u
    local -a units open=() closed=()
    mapfile -t units < <(top_units)
    for u in "${units[@]}"; do
        case $u in
            user.slice|"user-$3.slice")
                systemctl set-property --runtime "$u" AllowedCPUs= AllowedMemoryNodes= \
                    && open+=("$u") ;;
            *)
                systemctl set-property --runtime "$u" AllowedCPUs="$1" AllowedMemoryNodes="$2" \
                    && closed+=("$u") ;;
        esac || warn "could not change $u"
    done
    say "confined to CPUs $1 and memory node $2: ${closed[*]}"
    say "left open for benchmarks: ${open[*]}"
}

move_kthreads() {   # $1 = housekeeping CPUs
    local dir pid ppid allowed n=0
    cpulist_to_mask "$1" > /sys/devices/virtual/workqueue/cpumask \
        || warn "could not restrict the unbound workqueues"
    for dir in /proc/[0-9]*; do
        pid=${dir#/proc/}
        read -r ppid allowed < <(awk '/^PPid:/ {p = $2} /^Cpus_allowed_list:/ {c = $2}
                                      END {print p, c}' "$dir/status" 2>/dev/null)
        [ "$pid" = 2 ] || [ "${ppid:-}" = 2 ] || continue    # kernel threads only
        [[ ${allowed:-} == *[-,]* ]] || continue             # per-CPU threads stay put
        taskset -pc "$1" "$pid" >/dev/null 2>&1 && n=$(( n + 1 ))
    done
    say "unbound workqueues and $n kernel threads moved to CPUs $1"
}

move_irqs() {   # $1 = housekeeping CPUs
    local irq n=0
    cpulist_to_mask "$1" > /proc/irq/default_smp_affinity
    for irq in /proc/irq/[0-9]*; do
        # Per-CPU and managed interrupts refuse; isolcpus=managed_irq handles the latter.
        echo "$1" 2>/dev/null > "$irq/smp_affinity_list" && n=$(( n + 1 ))
    done
    say "default IRQ affinity and $n IRQs moved to CPUs $1"
}

# Find user-space processes allowed on both nodes. Those owned by uid $1, or inside
# cgroup $2 (a path prefix), are moved to the housekeeping CPUs; the rest are
# reported. Processes allowed on the benchmark node only (other benchmark runs) are
# left alone, and so are kernel threads (apply moves the ones that can be moved).
sweep_processes() {   # $1 = uid or "", $2 = cgroup prefix or "", $3 = hk CPUs, $4 = bench CPUs
    local dir key val name ppid uid allowed cg line c on_hk on_bench moved=0
    local -a others=()
    local -A hk_set=() bench_set=()
    for c in $(expand_cpulist "$3"); do hk_set[$c]=1; done
    for c in $(expand_cpulist "$4"); do bench_set[$c]=1; done
    for dir in /proc/[0-9]*; do
        name="" ppid="" uid="" allowed="" cg=""
        while read -r key val _; do
            case $key in
                Name:) name=$val ;;
                PPid:) ppid=$val ;;
                Uid:)  uid=$val ;;
                Cpus_allowed_list:) allowed=$val; break ;;
            esac
        done 2>/dev/null < "$dir/status"
        [ "${dir#/proc/}" = 2 ] || [ "$ppid" = 2 ] && continue
        # Quick exits: gone, a single CPU, or exactly one node's CPUs.
        [[ -n $allowed && $allowed == *[-,]* && $allowed != "$3" && $allowed != "$4" ]] || continue
        on_hk=0 on_bench=0
        for c in $(expand_cpulist "$allowed"); do
            [ -n "${hk_set[$c]:-}" ] && on_hk=1
            [ -n "${bench_set[$c]:-}" ] && on_bench=1
        done
        (( on_hk && on_bench )) || continue
        if [ -n "$2" ]; then
            while IFS= read -r line; do
                [[ $line == 0::* ]] && cg=${line#0::}
            done 2>/dev/null < "$dir/cgroup"
        fi
        if { [ -n "$1" ] && [ "$uid" = "$1" ]; } || { [ -n "$2" ] && [[ $cg == "$2"* ]]; }; then
            taskset -a -p -c "$3" "${dir#/proc/}" >/dev/null 2>&1 && { moved=$(( moved + 1 )); continue; }
        fi
        others+=("$name")
    done
    local what="user-space processes"
    if [ -n "$1$2" ]; then say "moved $moved processes to CPUs $3"; what="other processes"; fi
    if (( ${#others[@]} )); then
        warn "${#others[@]} $what may still run on node $BENCH_NODE:" \
             "$(printf '%s\n' "${others[@]}" | sort | uniq -c | sort -rn | head -12 \
                | awk '{printf "%s%s (%d)", s, $2, $1; s = ", "}')"
    fi
}

# Drop FILE, and the shared libraries it loads, from the page cache. Pages that
# running processes have mapped (libc, for one) stay cached, and so do inodes and
# directory entries; for a completely cold start, root still has to run
# 'sysctl -w vm.drop_caches=3'.
evict_file() {
    local f
    local -a files=("$1")
    mapfile -t -O 1 files < <(ldd "$1" 2>/dev/null | grep -o '/[^ ]*')
    for f in "${files[@]}"; do
        dd if="$f" iflag=nocache count=0 status=none 2>/dev/null || warn "could not evict $f"
    done
    say "dropped unmapped cached pages of: ${files[*]}"
}

cmd_apply() {
    local mode=${1:-lowest} user uid hk bench
    need_root
    check_mode "$mode"
    user=${BENCH_USER:-${SUDO_USER:-}}
    [ -n "$user" ] || die "run this with sudo from the account you benchmark from, or set BENCH_USER=name"
    uid=$(id -u "$user" 2>/dev/null) || die "unknown user: $user"
    hk=$(node_cpus "$HK_NODE"); bench=$(node_cpus "$BENCH_NODE")
    say "$(model_name): housekeeping on node $HK_NODE, benchmarks on node $BENCH_NODE for $user"
    check_cmdline
    stop_services
    swap_off
    set_sysctls
    set_memory
    limit_cstates
    set_core_clocks "$mode"
    set_uncore_clocks "$mode"
    confine_system "$hk" "$HK_NODE" "$uid"
    move_kthreads "$hk"
    move_irqs "$hk"
    # The account's current processes, including root-owned ones in its login
    # sessions (sshd-session, sudo), go to the housekeeping node too.
    sweep_processes "" "/user.slice/user-$uid.slice/" "$hk" "$bench"
    say "done; reboot to undo all of it"
}

cmd_clocks() {
    need_root
    check_mode "${1:-}"
    set_core_clocks "$1"
    set_uncore_clocks "$1"
}

cmd_run() {
    local hk bench cg eff c f user
    local -a envs=() evict=()
    while (( $# )); do
        case $1 in
            -C) [ -f "${2:-}" ] || die "-C needs an existing file"
                evict+=("$2"); shift 2 ;;
            -e) [[ ${2:-} == *=* ]] || die "-e needs VAR=VALUE"
                envs+=("$2"); shift 2 ;;
            --) shift; break ;;
            -*) die "unknown option: $1" ;;
            *)  break ;;
        esac
    done
    (( $# )) || die "usage: benchctl run [-C FILE]... [-e VAR=VALUE]... [--] COMMAND [ARGS...]"
    hk=$(node_cpus "$HK_NODE"); bench=$(node_cpus "$BENCH_NODE")

    # Only the account 'apply' was run for may use the benchmark node.
    cg=$(sed -n 's/^0:://p' /proc/self/cgroup)
    eff=/sys/fs/cgroup${cg%/}/cpuset.cpus.effective
    if [ -r "$eff" ]; then
        eff=" $(expand_cpulist "$(<"$eff")") "
        for c in $(expand_cpulist "$bench"); do
            [[ $eff == *" $c "* ]] \
                || die "this login may not use node $BENCH_NODE; run 'sudo benchctl apply' from this account first"
        done
    fi

    # Messages go to stderr so COMMAND's output stays clean.
    sweep_processes "$(id -u)" "" "$hk" "$bench" >&2
    for f in "${evict[@]}"; do evict_file "$f" >&2; done

    # Fixed environment, CPUs and memory on the benchmark node, and no address-space
    # randomisation for this process tree.
    user=$(id -un)
    exec env -i PATH=/usr/local/bin:/usr/bin HOME="${HOME:-/}" USER="$user" LOGNAME="$user" \
            LANG=C.UTF-8 "${envs[@]}" \
        numactl --cpunodebind="$BENCH_NODE" --membind="$BENCH_NODE" -- \
        setarch "$(uname -m)" -R -- "$@"
}

cmd_status() {
    local hk bench cpu p d s f kv key unit role now first list n
    local -A on_bench=()
    hk=$(node_cpus "$HK_NODE"); bench=$(node_cpus "$BENCH_NODE")
    for cpu in $(expand_cpulist "$bench"); do on_bench[$cpu]=1; done

    echo "Machine"
    echo "  CPU            $(model_name), microcode $(awk -F': ' '/^microcode/ {print $2; exit}' /proc/cpuinfo)"
    echo "  BIOS           $(cat /sys/class/dmi/id/bios_{vendor,version,date} 2>/dev/null | paste -sd' ')"
    echo "  kernel         $(uname -r)"
    echo "  command line   $(</proc/cmdline)"
    echo "  housekeeping   node $HK_NODE, CPUs $hk"
    echo "  benchmarks     node $BENCH_NODE, CPUs $bench"

    echo "Core clocks, MHz"
    for cpu in $(expand_cpulist "$(<"$CPU_SYS/online")"); do
        p=$CPU_SYS/cpu$cpu/cpufreq
        [ -d "$p" ] || { echo "  no cpufreq driver"; break; }
        role=house; [ -n "${on_bench[$cpu]:-}" ] && role=bench
        printf '  cpu%-2s %-5s  %-11s  pinned %4d-%-4d  now %4d   (hardware %d-%d)\n' \
            "$cpu" "$role" "$(<"$p/scaling_governor")" \
            $(( $(<"$p/scaling_min_freq") / 1000 )) $(( $(<"$p/scaling_max_freq") / 1000 )) \
            $(( $(<"$p/scaling_cur_freq") / 1000 )) \
            $(( $(<"$p/cpuinfo_min_freq") / 1000 )) $(( $(<"$p/cpuinfo_max_freq") / 1000 ))
    done

    echo "Uncore clocks, MHz"
    local -a doms=( "$UNCORE_SYS"/package_*_die_* )
    (( ${#doms[@]} )) || echo "  intel_uncore_frequency not loaded"
    for d in "${doms[@]}"; do
        now=n/a
        [ -r "$d/current_freq_khz" ] && now=$(( $(<"$d/current_freq_khz") / 1000 ))
        printf '  %s  pinned %4d-%-4d  now %4s   (hardware %d-%d)\n' "${d##*/}" \
            $(( $(<"$d/min_freq_khz") / 1000 )) $(( $(<"$d/max_freq_khz") / 1000 )) "$now" \
            $(( $(<"$d/initial_min_freq_khz") / 1000 )) $(( $(<"$d/initial_max_freq_khz") / 1000 ))
    done

    first=$(expand_cpulist "$bench"); first=${first%% *}
    list=""
    for s in "$CPU_SYS/cpu$first"/cpuidle/state[0-9]*; do
        [ "$(<"$s/disable")" = 0 ] && list+=" $(<"$s/name")"
    done
    echo "Idle states allowed on cpu$first:${list:- none}"

    n=0
    for f in "$CPU_SYS"/cpu[0-9]*/thermal_throttle/{core,package}_throttle_count; do
        n=$(( n + $(<"$f") ))
    done
    echo "Thermal throttle counters, total: $n (an increase during a run invalidates it)"

    echo "Sysctls (current / wanted)"
    for kv in "${SYSCTLS[@]}"; do
        key=${kv%%=*}
        printf '  %-34s %6s / %s\n' "$key" "$(sysctl -n "$key" 2>/dev/null)" "${kv#*=}"
    done
    echo "Transparent huge pages: $(</sys/kernel/mm/transparent_hugepage/enabled)," \
         "defrag: $(</sys/kernel/mm/transparent_hugepage/defrag)"
    echo "Active swap devices: $(swapon --noheadings --show=NAME | wc -l)"

    echo "Daemons"
    for unit in "${DAEMONS[@]}"; do
        unit_exists "$unit" || continue
        printf '  %-30s %s\n' "$unit" "$(systemctl is-active "$unit")"
    done
    echo "  active timers: $(systemctl list-units --type=timer --state=active --no-legend --plain | wc -l)"

    echo "Where systemd may run things"
    while read -r unit; do
        printf '  %-16s CPUs %-18s memory nodes %s\n' "$unit" \
            "$(systemctl show -P EffectiveCPUs "$unit")" "$(systemctl show -P EffectiveMemoryNodes "$unit")"
    done < <(top_units)
    echo "Unbound workqueue CPU mask: $(</sys/devices/virtual/workqueue/cpumask)"
    sweep_processes "" "" "$hk" "$bench" 2>&1

    list=""
    for d in /proc/irq/[0-9]*; do
        [ -r "$d/effective_affinity_list" ] || continue
        for cpu in $(expand_cpulist "$(<"$d/effective_affinity_list")"); do
            [ -n "${on_bench[$cpu]:-}" ] || continue
            local -a handlers=()
            for s in "$d"/*/; do s=${s%/}; handlers+=("${s##*/}"); done
            list+=" ${d##*/}"
            (( ${#handlers[@]} )) && list+="(${handlers[*]})"
            break
        done
    done
    echo "IRQs that can fire on benchmark CPUs:${list:- none}"

    list=""
    for f in "$CPU_SYS"/vulnerabilities/*; do
        [[ $(<"$f") == Mitigation* ]] && list+=" ${f##*/}"
    done
    echo "CPU vulnerabilities still mitigated:${list:- none}"
}

usage() { sed -n '3,32s/^# \{0,1\}//p' "$0"; }

main() {
    case ${1:-} in
        apply)  shift; cmd_apply "$@" ;;
        clocks) shift; cmd_clocks "$@" ;;
        run)    shift; cmd_run "$@" ;;
        status) cmd_status ;;
        -h|--help|help|"") usage ;;
        *) usage >&2; exit 2 ;;
    esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
```

## make-full-guide.sh

```bash
#!/bin/bash
#
# make-full-guide.sh - rebuild GUIDE-full.md and SHA256SUMS.
#
# GUIDE-full.md is README.md with every script in this folder appended, so the
# guide and the scripts can be read (or printed) as one document. Run this
# after editing any file here; it needs no root.
#
# Usage: ./make-full-guide.sh

set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

{
    cat README.md
    printf '\n---\n\n# Appendix: the scripts\n\n'
    printf 'Generated by `make-full-guide.sh` from the files in this folder. '
    printf 'Edit those files, then run it again; do not edit this copy.\n'
    for f in lib/common.sh scripts/*.sh benchctl.sh make-full-guide.sh; do
        printf '\n## %s\n\n```bash\n' "$f"
        cat "$f"
        printf '```\n'
    done
} > GUIDE-full.md

find . -type f ! -name SHA256SUMS ! -name '*.tar.gz' -printf '%P\n' | sort \
    | xargs -d '\n' sha256sum > SHA256SUMS

echo "Wrote GUIDE-full.md and SHA256SUMS."
```
