#!/bin/bash
#
# 30-install.sh - install the tools and benchctl (step 3).
#
# Installs whichever of numactl, perf, kernel-tools (turbostat) and hyperfine
# are missing, and copies benchctl.sh from this folder to
# /usr/local/sbin/benchctl. Records the packages it installed in
# ~/bench-backup/installed-packages.txt, so 90-remove-tools.sh can remove
# exactly those. Without --apply it only shows what it would do.
#
# Usage: sudo ./scripts/30-install.sh [--apply]

source "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
need_root
for a in "$@"; do
    case $a in --apply) APPLY=1 ;; *) die "usage: sudo $0 [--apply]" ;; esac
done
banner_dry_run
record=$BACKUP_ROOT/installed-packages.txt

section "Packages"
missing=()
for p in "${PACKAGES[@]}"; do
    if rpm -q "$p" >/dev/null 2>&1; then pass "$(rpm -q "$p")"; else missing+=("$p"); fi
done
if (( ${#missing[@]} )); then
    act dnf install -y "${missing[@]}"
    if (( APPLY )); then
        mkdir -p "$BACKUP_ROOT"
        printf '%s\n' "${missing[@]}" >> "$record"
        chown -R "$TARGET_USER": "$BACKUP_ROOT"
    fi
    info "without access to the Fedora repositories: download the RPMs on another Fedora $EXPECTED_FEDORA machine, copy them here and run  sudo dnf install ./*.rpm"
fi

section "benchctl"
src=$BUNDLE_DIR/benchctl.sh
[ -f "$src" ] || die "$src not found"
if [ -f "$BENCHCTL_DEST" ] && cmp -s "$src" "$BENCHCTL_DEST"; then
    pass "$BENCHCTL_DEST is the same as this folder's benchctl.sh"
else
    [ -f "$BENCHCTL_DEST" ] && info "$BENCHCTL_DEST differs from this folder's benchctl.sh and will be replaced"
    act install -m 755 -o root -g root "$src" "$BENCHCTL_DEST"
fi

if (( ! APPLY )); then
    note "\nRun again with --apply to make these changes."
    exit 0
fi

section "Check"
for p in "${PACKAGES[@]}"; do
    if rpm -q "$p" >/dev/null 2>&1; then pass "$p installed"; else fail "$p is not installed"; fi
done
for c in numactl perf turbostat hyperfine; do
    if command -v "$c" >/dev/null; then pass "$c found"; else fail "$c not found"; fi
done
if cmp -s "$src" "$BENCHCTL_DEST"; then pass "$BENCHCTL_DEST installed"; else fail "$BENCHCTL_DEST differs"; fi
if "$BENCHCTL_DEST" --help >/dev/null 2>&1; then pass "benchctl runs"; else fail "benchctl --help failed"; fi
summary
