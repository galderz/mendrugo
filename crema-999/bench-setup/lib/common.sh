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
