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
