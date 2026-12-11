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
