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
