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
