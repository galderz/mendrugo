#!/bin/bash
#
# 10-backup.sh - save the boot configuration, the files earlier attempts
# touched, service states and a snapshot of the system.
#
#   original         before any change (step 1, backup B1)        -> 1-original
#   before-cmdline   before the kernel change (step 5, backup B3)  -> 2-before-cmdline
#   working          once everything works (step 5, backup B4)     -> 3-working
#
# Backups go to ~/bench-backup of the account that ran sudo. An existing backup
# is never overwritten: --again saves another copy with a timestamp. Afterwards
# the whole folder is packed into ~/bench-backup.tar.gz to copy off the machine.
#
# Usage: sudo ./scripts/10-backup.sh original|before-cmdline|working [--again]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root

usage="usage: sudo $0 original|before-cmdline|working [--again]"
stage="" again=0
for a in "$@"; do
    case $a in
        original)       stage=1-original ;;
        before-cmdline) stage=2-before-cmdline ;;
        working)        stage=3-working ;;
        --again)        again=1 ;;
        *)              die "$usage" ;;
    esac
done
[ -n "$stage" ] || die "$usage"

dest=$BACKUP_ROOT/$stage
if [ -e "$dest" ]; then
    (( again )) || die "$dest already exists and is kept as it is. Use --again to save another copy next to it."
    dest=$dest-$(date +%Y%m%d-%H%M%S)
fi
mkdir -p "$dest" || die "cannot create $dest"
note "Saving to $dest"

save() {    # save FILE COMMAND...: store COMMAND's output in FILE
    local f=$1
    shift
    if ! "$@" > "$dest/$f" 2>/dev/null < /dev/null; then
        printf '(command failed or not available: %s)\n' "$*" >> "$dest/$f"
    fi
}

keep() {    # keep PATH NAME: copy a file or folder, if it exists
    [ -e "$1" ] || return 0
    cp -a "$1" "$dest/$2" || warn "could not copy $1"
}

units_state() {
    local u
    for u in "${PRESET_UNITS[@]}" "${SESSION_DAEMONS[@]}"; do
        unit_installed "$u" || continue
        printf '%-32s enabled=%-16s active=%s\n' "$u" \
            "$(systemctl is-enabled "$u" 2>/dev/null)" "$(systemctl is-active "$u" 2>/dev/null)"
    done | sort -u
}

# Boot configuration
save proc-cmdline.txt       cat /proc/cmdline
save grubby-info-all.txt    grubby --info=ALL
save grubenv.txt            grub2-editenv list
keep /boot/loader/entries   loader-entries
keep /etc/default/grub      etc-default-grub
keep /etc/kernel/cmdline    etc-kernel-cmdline

# Files earlier attempts touched
keep /etc/sysctl.d          sysctl.d
keep /etc/fstab             fstab
keep /etc/tuned             tuned
keep "$ZRAM_CONF"           zram-generator.conf

# Services
save unit-files.txt         systemctl list-unit-files --type=service,timer --no-pager
save timers.txt             systemctl list-timers --all --no-pager
save units-of-interest.txt  units_state
save tuned-active.txt       tuned-adm active

# System snapshot
save os-release.txt         cat /etc/os-release
save uname.txt              uname -a
save kernels.txt            rpm -q kernel-core
save firmware.txt           bios_info
save lscpu.txt              lscpu
save numa.txt               grep -s . "$NODE_SYS"/node[0-9]*/cpulist
save cpufreq.txt            grep -rs . "$CPU_SYS/cpufreq"
save cpuidle.txt            grep -s . "$CPU_SYS"/cpu[0-9]*/cpuidle/state[0-9]*/name "$CPU_SYS"/cpu[0-9]*/cpuidle/state[0-9]*/disable
save uncore.txt             grep -rs . "$UNCORE_SYS"
save vulnerabilities.txt    grep -s . "$CPU_SYS"/vulnerabilities/*
save swap.txt               swapon --show
save sysctl-a.txt           sysctl -a

{
    echo "stage:   ${dest##*/}"
    echo "created: $(date -Is)"
    echo "host:    $(hostname)"
    echo "account: $TARGET_USER"
    echo
    (cd "$dest" && find . -type f ! -name MANIFEST.txt -print0 | sort -z | xargs -0 -r sha256sum)
} > "$dest/MANIFEST.txt"

chown -R "$TARGET_USER": "$BACKUP_ROOT"
tar -czf "$BACKUP_ARCHIVE" -C "$(dirname "$BACKUP_ROOT")" "$(basename "$BACKUP_ROOT")" \
    || die "could not create $BACKUP_ARCHIVE"
chown "$TARGET_USER": "$BACKUP_ARCHIVE"

section "Saved"
pass "$dest ($(find "$dest" -type f | wc -l) files, list and checksums in MANIFEST.txt)"
pass "the whole backup folder is packed into $BACKUP_ARCHIVE"
note "\nCopy $BACKUP_ARCHIVE off this machine now (USB stick or your workstation)."
note "A backup kept only on a machine that no longer boots can't help."
summary
