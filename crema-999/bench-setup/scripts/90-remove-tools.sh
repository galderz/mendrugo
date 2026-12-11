#!/bin/bash
#
# 90-remove-tools.sh - remove benchctl, and with --packages the packages that
# 30-install.sh installed (step 8). Without --apply it only shows what it
# would do.
#
# Usage: sudo ./scripts/90-remove-tools.sh [--apply] [--packages]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
packages=0
for a in "$@"; do
    case $a in
        --apply)    APPLY=1 ;;
        --packages) packages=1 ;;
        *)          die "usage: sudo $0 [--apply] [--packages]" ;;
    esac
done
banner_dry_run
record=$BACKUP_ROOT/installed-packages.txt

section "benchctl"
if [ -e "$BENCHCTL_DEST" ]; then act rm -f -- "$BENCHCTL_DEST"; else pass "not installed"; fi

section "Packages"
installed=()
[ -s "$record" ] && mapfile -t installed < <(sort -u "$record")
if (( ${#installed[@]} == 0 )); then
    info "30-install.sh recorded no packages in $record: nothing to remove"
elif (( packages )); then
    act dnf remove -y "${installed[@]}"
    act rm -f -- "$record"
else
    info "kept: ${installed[*]} (add --packages to remove them)"
fi

if (( ! APPLY )); then
    note "\nRun again with --apply to make these changes."
    exit 0
fi

section "Check"
if [ -e "$BENCHCTL_DEST" ]; then fail "$BENCHCTL_DEST still exists"; else pass "benchctl removed"; fi
if (( packages )); then
    for p in "${installed[@]}"; do
        if rpm -q "$p" >/dev/null 2>&1; then fail "$p is still installed"; else pass "$p removed"; fi
    done
fi
summary
