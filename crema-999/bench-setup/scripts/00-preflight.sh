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
