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
