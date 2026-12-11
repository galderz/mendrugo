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
