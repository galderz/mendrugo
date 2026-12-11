#!/bin/bash
#
# 50-kernel-cmdline.sh - add the agreed kernel parameters (step 5).
#
# Takes backup B3 first (10-backup.sh before-cmdline) if it doesn't exist yet,
# then sets these parameters on every boot entry:
#   mitigations=off isolcpus=managed_irq,1,3,5,7,9,11 rcu_nocbs=1,3,5,7,9,11 tsc=reliable
# and checks the result. --show-grub-menu also keeps the GRUB menu visible at
# every boot, which makes recovery (R1) easier. Without --apply it only shows
# what it would do. Reboot afterwards, with the console open.
#
# Usage: sudo ./scripts/50-kernel-cmdline.sh [--apply] [--show-grub-menu]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
show_menu=0
for a in "$@"; do
    case $a in
        --apply)          APPLY=1 ;;
        --show-grub-menu) show_menu=1 ;;
        *)                die "usage: sudo $0 [--apply] [--show-grub-menu]" ;;
    esac
done
banner_dry_run

section "Backup B3"
if [ -d "$BACKUP_ROOT/2-before-cmdline" ]; then
    pass "$BACKUP_ROOT/2-before-cmdline exists"
elif (( APPLY )); then
    "$BUNDLE_DIR/scripts/10-backup.sh" before-cmdline || die "the backup failed: nothing was changed"
else
    info "would run: scripts/10-backup.sh before-cmdline"
fi

section "Boot entries now"
while IFS=$'\t' read -r kernel args; do info "${kernel##*/}: $args"; done < <(grubby_entries)

section "Change"
(( show_menu )) && act grub2-editenv - unset menu_auto_hide
act grubby --update-kernel=ALL --remove-args="${KERNEL_ARG_KEYS[*]}"
act grubby --update-kernel=ALL --args="${KERNEL_ARGS[*]}"

if (( ! APPLY )); then
    note "\nRun again with --apply (add --show-grub-menu to keep the GRUB menu visible at every boot)."
    exit 0
fi

section "Check"
check_boot_entries
check_future_kernels
if grub2-editenv list 2>/dev/null | grep -q '^menu_auto_hide=1'; then
    info "the GRUB menu stays hidden; hold Shift or press F8 during boot to show it"
else
    pass "the GRUB menu shows at every boot"
fi
note "\nNext: reboot with the console open (sudo systemctl reboot)."
note "If it doesn't boot, follow R1 in README.md. After the boot: sudo ./scripts/60-check-after-kernel.sh"
summary
