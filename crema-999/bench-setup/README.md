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
