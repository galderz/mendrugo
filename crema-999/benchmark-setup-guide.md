# Benchmark machine setup guide

Dell PowerEdge T440 · 2 × Intel Xeon Bronze 3204 · Fedora 45 Server

This guide applies every agreed change in a safe order, says which backups to make and when, and puts all recovery steps in one place. The `benchctl` script itself is a separate file.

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
| Kernel command line (4 parameters) | Boot entries | Yes | [R2](#r2-remove-the-parameters-permanently) |
| BIOS settings | Firmware | Yes | [R6](#r6-bios-settings) |
| `benchctl` and the tools it uses | `/usr/local/sbin`, RPM packages | Yes, as files only; nothing runs at boot | [Step 8](#step-8--ending-a-session-or-removing-everything) |
| Everything `sudo benchctl apply` does | `/proc`, `/sys`, `/run` | **No** | Reboot |
| GRUB menu always visible (optional) | GRUB environment | Yes | [Step 8](#step-8--ending-a-session-or-removing-everything) |

**Setup takes two reboots:** one for the BIOS settings (Step 4) and one for the kernel command line (Step 5). Each reboot changes only one thing, so if something goes wrong you know which change caused it.

---

## Before you start

- **Console access:** a monitor and keyboard, or the iDRAC Virtual Console. You need it for the BIOS (Step 4) and for recovery from GRUB ([R1](#r1-boot-once-without-the-new-parameters)). SSH can't reach either.
- **A freshly booted machine.** Don't run `benchctl apply` before starting. It masks `tuned` until the next reboot, and Step 2 needs `tuned` running.
- **`benchctl.sh`** copied onto the machine.
- **Optional:** a Fedora 45 Server USB stick, the last-resort recovery tool ([R4](#r4-nothing-boots-and-grub-cant-be-reached)).

---

## Backups: what and when

| # | What | When | Used for |
|---|---|---|---|
| B1 | Boot configuration, config files from earlier attempts, service states, baseline system information | Step 1, before any change | Comparing and restoring anything changed in Steps 2–5 |
| B2 | BIOS configuration (iDRAC export, or photos of the BIOS screens) | Step 1 with iDRAC, otherwise at the start of Step 4 before changing anything | Restoring the BIOS ([R6](#r6-bios-settings)) |
| B3 | Boot configuration after the cleanup | Step 5a, just before adding the new kernel parameters | Undoing the kernel change ([R3](#r3-compare-with-or-restore-from-the-backups)) |
| B4 | Boot configuration once the new parameters work | Step 5g | Getting back to a known-good benchmark setup, for example after a kernel update |

Copy `~/bench-backup` to another machine or a USB stick after Steps 1 and 5. A backup kept only on a machine that won't boot can't help you.

---

## Step 1 — Back up (before changing anything)

### 1a. Operating system (B1)

```bash
B=~/bench-backup/1-original
mkdir -p "$B"
cat /proc/cmdline                      > "$B/proc-cmdline.txt"
sudo grubby --info=ALL                 > "$B/grubby-info-all.txt"
sudo grub2-editenv list                > "$B/grubenv.txt"
sudo cp -a /boot/loader/entries          "$B/loader-entries"
sudo cp -a /etc/default/grub             "$B/etc-default-grub"
[ -f /etc/kernel/cmdline ] && sudo cp -a /etc/kernel/cmdline "$B/etc-kernel-cmdline"
sudo cp -a /etc/sysctl.d                 "$B/sysctl.d"
sudo cp -a /etc/fstab                    "$B/fstab"
[ -d /etc/tuned ] && sudo cp -a /etc/tuned "$B/tuned"
[ -f /etc/systemd/zram-generator.conf ] && sudo cp -a /etc/systemd/zram-generator.conf "$B/"
systemctl list-unit-files --type=service,timer --no-pager > "$B/unit-files.txt"
systemctl list-timers --all --no-pager > "$B/timers.txt"
lscpu                                  > "$B/lscpu.txt"
sudo sysctl -a                         > "$B/sysctl-a.txt" 2>/dev/null
cat /sys/class/dmi/id/bios_version     > "$B/bios-version.txt"
sudo chown -R "$USER": ~/bench-backup
```

### 1b. BIOS (B2)

With iDRAC access, export a Server Configuration Profile:
1. In the iDRAC9 web interface, go to **Configuration → Server Configuration Profile → Export**.
2. Set **Location Type** to Local, give it a file name, and under **Export Components** select **BIOS**.
3. Use **Export type: Basic** and save the file off the machine.

Without iDRAC access, photograph the **System Profile Settings** and **Memory Settings** screens at the start of Step 4, before changing anything.

Don't update the BIOS while you're benchmarking. A firmware update changes results. Step 1a recorded the BIOS version, and `benchctl status` prints it.

### 1c. Copy the backup off the machine

```bash
tar -czf ~/bench-backup.tar.gz -C ~ bench-backup
# then copy ~/bench-backup.tar.gz to your workstation or a USB stick
```

---

## Step 2 — Remove the persistent changes from earlier attempts

Every command here is harmless if you never made that change. Nothing takes effect until the reboot in Step 4.

```bash
# tuned: back to Fedora's recommended profile; delete the custom "benchmark" profile.
# Skip these three lines if tuned isn't installed. If you installed tuned only for
# this project, run "sudo dnf remove tuned" instead.
sudo systemctl start tuned
sudo tuned-adm profile "$(tuned-adm recommend)"
sudo rm -rf /etc/tuned/profiles/benchmark /etc/tuned/benchmark

# sysctl files from earlier answers
sudo rm -f /etc/sysctl.d/99-perf.conf /etc/sysctl.d/99-bench.conf

# zram swap: remove the empty file that turned it off (only if it is empty)
f=/etc/systemd/zram-generator.conf
[ -f "$f" ] && [ ! -s "$f" ] && sudo rm "$f"

# services and timers back to Fedora's default enabled/disabled state
for u in tuned.service irqbalance.service dnf-makecache.timer fstrim.timer plocate-updatedb.timer; do
    sudo systemctl preset "$u" 2>/dev/null
done

# kernel parameters added by earlier answers
sudo grubby --update-kernel=ALL --remove-args="nosmt isolcpus rcu_nocbs irqaffinity intel_idle.max_cstate nowatchdog transparent_hugepage tsc mitigations"
sudo grubby --info=DEFAULT    # the args= line should contain none of the parameters above
```

If you commented out a swap line in `/etc/fstab` earlier, uncomment it with `sudoedit /etc/fstab`.

---

## Step 3 — Install the tools and benchctl

```bash
sudo dnf install numactl perf kernel-tools hyperfine
sudo install -m 755 benchctl.sh /usr/local/sbin/benchctl
benchctl --help
```

If the machine can't reach the Fedora repositories, download the RPMs on another Fedora 45 machine, copy them over, and run `sudo dnf install ./*.rpm`.

---

## Step 4 — Reboot 1: BIOS settings

1. Run `sudo systemctl reboot` and watch the console.
2. At the Dell logo, press **F2** (System Setup).
3. Go to **System Setup Main Menu → System BIOS → System Profile Settings**.
4. If you couldn't export the BIOS in Step 1b, photograph this screen and **Memory Settings** now (B2).
5. Set **System Profile** to **Custom**. The other options are read-only until you do.
6. Change the settings:

| Setting | Set to | Why |
|---|---|---|
| CPU Power Management | **OS DBPM** | Required. Lets Linux control the core clocks. With the default, System DBPM (DAPC), Linux has no frequency driver. |
| Uncore Frequency | **Dynamic** | Required. "Maximum" fixes the uncore at its top speed, so `lowest` mode can't lower it. |
| Monitor/Mwait | **Enabled** | Required. Linux's idle driver uses it. |
| C States, C1E | Enabled (default) | `benchctl` turns off the deeper idle states for the session only. |
| Energy Efficient Policy | default | `benchctl` sets the energy bias for the session. |
| CPU Interconnect Bus Link Power Management | **Disabled** | Stops the links between the sockets from sleeping. Waking them adds latency, and your disk reads cross them. Only the BIOS controls this. |
| PCI ASPM L1 Link Power Management | **Disabled** | The same for the PCIe links to the disk controller and NICs. |
| Memory Patrol Scrub | Disabled (optional) | No background scrubbing of all memory. The trade-off: memory errors are only found when the data is read. |
| Memory Frequency / Memory Refresh Rate / Write Data CRC | Maximum Performance / 1x / Disabled (defaults) | Already right. DDR4-2133 is this CPU's limit. |
| Turbo Boost, Logical Processor | leave | No effect on the Bronze 3204. |

7. Under **Memory Settings**, check that **Node Interleaving** is **Disabled**. It must be, or Linux wouldn't show two NUMA nodes.
8. Leave the **Processor Settings** (prefetchers and so on) at their defaults. They're part of what you're measuring.
9. Click **Back**, then **Finish**, and answer **Yes** to save. On the main menu, click **Finish** again and confirm the exit. The machine boots Fedora.

**Check after the boot:**

```bash
cat /proc/cmdline                                             # none of the Step 2 parameters
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver       # intel_pstate
cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_{min,max}_freq   # lowest frequency, then 1900000
sudo modprobe intel_uncore_frequency
grep . /sys/devices/system/cpu/intel_uncore_frequency/*/initial_{min,max}_freq_khz   # min lower than max
swapon --show                                                 # zram swap is back
tuned-adm active                                              # Fedora's recommended profile (if tuned is installed)
```

- `scaling_driver` missing: CPU Power Management isn't set to OS DBPM.
- Uncore min equal to max: Uncore Frequency isn't Dynamic.

This is also a good moment to record baseline numbers on the untuned machine.

---

## Step 5 — Reboot 2: kernel command line

### 5a. Back up the boot configuration (B3)

```bash
B=~/bench-backup/2-before-cmdline
mkdir -p "$B"
cat /proc/cmdline              > "$B/proc-cmdline.txt"
sudo grubby --info=ALL         > "$B/grubby-info-all.txt"
sudo cp -a /boot/loader/entries  "$B/loader-entries"
sudo cp -a /etc/default/grub     "$B/etc-default-grub"
[ -f /etc/kernel/cmdline ] && sudo cp -a /etc/kernel/cmdline "$B/etc-kernel-cmdline"
sudo chown -R "$USER": ~/bench-backup
```

### 5b. Optional: always show the GRUB menu

Fedora hides the GRUB menu after a successful boot. Turning that off makes recovery ([R1](#r1-boot-once-without-the-new-parameters)) easier.

```bash
sudo grub2-editenv - unset menu_auto_hide
```

### 5c. Add the parameters

```bash
sudo grubby --update-kernel=ALL --args="mitigations=off isolcpus=managed_irq,1,3,5,7,9,11 rcu_nocbs=1,3,5,7,9,11 tsc=reliable"
```

Write the CPU lists out in full, as above. The kernel doesn't understand `lscpu`'s `1-11:2` shorthand.

### 5d. Check before rebooting

```bash
sudo grubby --info=ALL | grep -E '^(kernel|args)'   # every kernel's args include the four parameters
grep GRUB_CMDLINE_LINUX /etc/default/grub
cat /etc/kernel/cmdline 2>/dev/null
```

If `/etc/default/grub` or `/etc/kernel/cmdline` lacks the parameters, a future kernel update may install a kernel without them. `benchctl apply` warns when that happens; re-run 5c and reboot.

### 5e. Reboot with the console open

```bash
sudo systemctl reboot
```

If it doesn't boot, or boots but misbehaves, go to [R1](#r1-boot-once-without-the-new-parameters).

### 5f. Check after the boot

```bash
cat /proc/cmdline                                    # contains the four parameters
grep . /sys/devices/system/cpu/vulnerabilities/*     # mostly "Vulnerable" now
```

### 5g. Save the working configuration (B4), then copy the backups off the machine

```bash
B=~/bench-backup/3-working
mkdir -p "$B"
cat /proc/cmdline        > "$B/proc-cmdline.txt"
sudo grubby --info=ALL   > "$B/grubby-info-all.txt"
sudo chown -R "$USER": ~/bench-backup
tar -czf ~/bench-backup.tar.gz -C ~ bench-backup
```

Setup is complete. From here on, only Steps 6 and 7 repeat.

---

## Step 6 — After every boot

1. **Log in first.** Open every SSH or console session you'll use during the session. `apply` also moves the root-owned helper processes of sessions that already exist, which `run` can't move on its own.
2. **Apply the settings.** Use `lowest` for tracing, or `base` for TMA and timing runs.

   ```bash
   sudo benchctl apply lowest
   ```

3. **Check them:**

   ```bash
   benchctl status
   ```

| `status` section | Expected |
|---|---|
| Core clocks | Every CPU: governor `performance`, pinned min = max (the lowest frequency, or 1900 in `base` mode) |
| Uncore clocks | Both packages pinned min = max; `now` matches |
| Idle states allowed on cpu1 | `POLL C1` |
| Thermal throttle counters | Write the number down; it must not rise during runs |
| Sysctls | current = wanted on every line |
| Transparent huge pages / swap | `[never]` / `0` |
| Daemons / active timers | inactive / `0` |
| Where systemd may run things | `init.scope`, `system.slice` and other users' slices: CPUs `0 2 4 6 8 10`, memory node `0`. `user.slice` and your `user-<uid>.slice`: all CPUs |
| Unbound workqueue CPU mask | `555` |
| Process warning | None, or only processes you expect |
| IRQs on benchmark CPUs | None, or only storage queue interrupts (they're idle unless node 1 does disk I/O) |
| CPU vulnerabilities still mitigated | None, or only ones the microcode enforces |

Re-running `sudo benchctl apply` is harmless. Do it after anyone else logs in, or after you open new sessions you want cleaned up.

---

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

# Save the machine state with every set of results
benchctl status > "results/status-$(date +%F-%H%M).txt"
```

- `-C FILE` drops FILE and its shared libraries from the page cache first, without root. Pages other processes have mapped (libc) and file metadata stay cached. For a completely cold start, run `sudo sysctl -w vm.drop_caches=3` before the run.
- Writing perf output to `/dev/shm` keeps disk writes out of the trace.
- TMA proportions are only representative at `base`. At `lowest`, memory costs fewer core cycles, so the profile looks less memory-bound than it really is.
- A rising thermal throttle counter invalidates the runs made since you last checked it.
- An SSH session opened during a run may be scheduled on node 1 until the next `benchctl run` moves it.

---

## Step 8 — Ending a session or removing everything

| Goal | Do this |
|---|---|
| Back to a normal machine (keeps the kernel and BIOS changes) | `sudo systemctl reboot` |
| Remove the kernel parameters | [R2](#r2-remove-the-parameters-permanently) |
| Hide the GRUB menu again (if you did 5b) | `sudo grub2-editenv - set menu_auto_hide=1` |
| Restore the BIOS | [R6](#r6-bios-settings) |
| Remove the tools | `sudo rm /usr/local/sbin/benchctl`; optionally `sudo dnf remove hyperfine numactl` |

---

## Recovery (everything in one place)

### R1. Boot once without the new parameters

Use this when the machine won't boot, or boots but misbehaves, after Step 5.

1. Open the console (monitor or iDRAC Virtual Console) and reboot.
2. After the Dell logo, **hold the left Shift key**, or press **F8** repeatedly, until the GRUB menu appears. If you did 5b, it appears anyway. Esc also works, but on some machines it opens the firmware setup instead.
3. Highlight the top entry and press **e**.
4. Find the line that starts with `linux`. Use the arrow keys and Delete/Backspace to remove `mitigations=off`, `isolcpus=…`, `rcu_nocbs=…` and `tsc=reliable`.
5. Press **Ctrl-X** (or **F10**) to boot. The edit applies to this boot only.
6. Once you're in, make it permanent with R2.

### R2. Remove the parameters permanently

From a running system:

```bash
sudo grubby --update-kernel=ALL --remove-args="mitigations isolcpus rcu_nocbs tsc"
sudo grubby --info=ALL | grep -E '^(kernel|args)'   # check they're gone
sudo systemctl reboot
```

### R3. Compare with or restore from the backups

```bash
diff <(sudo grubby --info=ALL) ~/bench-backup/2-before-cmdline/grubby-info-all.txt
diff /etc/default/grub         ~/bench-backup/2-before-cmdline/etc-default-grub
diff /etc/kernel/cmdline       ~/bench-backup/2-before-cmdline/etc-kernel-cmdline   # if both exist
```

To put a saved file back:

```bash
sudo cp ~/bench-backup/2-before-cmdline/etc-default-grub /etc/default/grub
sudo cp ~/bench-backup/2-before-cmdline/etc-kernel-cmdline /etc/kernel/cmdline   # if it existed
sudo restorecon -v /etc/default/grub /etc/kernel/cmdline
```

Fix the boot entries themselves with `grubby` (R2), not by copying the saved `loader-entries` back. After a kernel update, the saved entries point to kernels that no longer exist. Use them as a reference only. `1-original` holds the state before Step 2; `3-working` holds the known-good benchmark setup.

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

If `sudo benchctl apply` warns that the command line lacks a parameter, the new kernel was installed without it. Re-run Step 5c, reboot, and check with 5f.

### R6. BIOS settings

Use any of these:
- In **F2 → System BIOS → System Profile Settings**, set **System Profile** back to its original value (Dell's default is Performance Per Watt Optimized (DAPC)). Every setting the profile controls goes back to that profile's values. Then use Finish, Yes, Finish.
- Use your photos from Step 1b/4 to set each value back by hand.
- In iDRAC, go to **Configuration → Server Configuration Profile → Import** and import the B2 export.

None of the BIOS changes in Step 4 stop the machine from booting.

### R7. Anything `benchctl apply` changed

Reboot. Nothing it does survives a reboot, so there's nothing to restore.

---

## Reference

### Kernel parameters

| Parameter | Effect |
|---|---|
| `mitigations=off` | Turns off the kernel's CPU-vulnerability mitigations. They make syscalls and page faults, the bulk of process startup, more expensive. Acceptable only because this machine is isolated and not in production. |
| `isolcpus=managed_irq,1,3,5,7,9,11` | Keeps managed interrupts (multi-queue storage) off node 1. These can't be moved at runtime. There's no `domain` flag, so the scheduler still balances threads across node 1. |
| `rcu_nocbs=1,3,5,7,9,11` | RCU callbacks run in kernel threads that `benchctl` places on node 0. |
| `tsc=reliable` | Stops the clocksource watchdog. Its timer visits every CPU twice a second and reads the slow HPET. |

### What `sudo benchctl apply` does, in order

1. Stops `tuned`, `tuned-ppd`, `power-profiles-daemon`, `thermald` and `irqbalance`, and masks them until reboot. `tuned` restores its own changes as it stops.
2. Stops all timers and turns swap off.
3. Sets these sysctls:
   - `perf_event_paranoid=-1`, `kptr_restrict=0`, `perf_cpu_time_max_percent=0`, `perf_event_mlock_kb=16384`
   - `nmi_watchdog=0`, `watchdog=0`
   - `numa_balancing=0`, `compaction_proactiveness=0`, `zone_reclaim_mode=0`
4. Turns transparent huge pages and KSM off.
5. Disables idle states deeper than C1 on every CPU.
6. Pins the core clocks: governor `performance`, min = max, energy bias set to performance.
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
