#!/usr/bin/env bash
# Reconstruct the rejected two-symlink control in a fresh export.
set -euo pipefail
root=${1:?G0 prepare.sh directory}
repo="$root/symlinks"
mkdir "$repo"
git archive 2ea8d0ade | tar xf - -C "$repo"
rustc="$repo/rust/private/rustc.bzl"
awk '
    /declared_env = ctx.actions.declare_file/ {
        print "        stable = ctx.actions.declare_file(crate_info.output.basename + \".stable-status.txt\", sibling = crate_info.output)"
        print "        volatile = ctx.actions.declare_file(crate_info.output.basename + \".volatile-status.txt\", sibling = crate_info.output)"
        print "        ctx.actions.symlink(output = stable, target_file = ctx.info_file)"
        print "        ctx.actions.symlink(output = volatile, target_file = ctx.version_file)"
        active = 1
    }
    active {gsub(/ctx.info_file/, "stable"); gsub(/ctx.version_file/, "volatile")}
    {print}
' "$rustc" > "$rustc.tmp"
cp "$rustc.tmp" "$rustc"
if bash g02/c/status.sh "$root" "$repo" Via strip; then
    echo "two-symlink failure no longer reproduced" >&2
    exit 1
fi
grep -Fx '43 55' "$root/logs/ViaVolatile.stdout"
jq -se 'any(.[]; .targetLabel=="//audit:stamped" and .mnemonic=="Rustc")' \
    "$root/logs/ViaVolatile.json" >/dev/null
