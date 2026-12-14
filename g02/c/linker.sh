#!/usr/bin/env bash
# In a G0 downstream export prepared against 1e9079da, opt in only //:check.
set -euo pipefail
root=${1:?G0 prepare.sh and prepare-downstream.sh directory}
export USE_BAZEL_VERSION=9.3.1 TMPDIR="$root/tmp-a"
mkdir -p "$TMPDIR" "$root/logs"
run() {
    local name=$1 source=$2
    local repo="$root/$name-export"
    mkdir "$repo"
    git archive "$source" | tar xf - -C "$repo"
    local rustc="$repo/rust/private/rustc.bzl"
    awk '
        !seen && /^            # execution_requirements = .*supports-path-mapping/ {
            print "            execution_requirements = {\"supports-path-mapping\": \"\"} if ctx.label.name == \"check\" else {},"
            seen = 1
            next
        }
        {print}
        END {if(!seen) exit 2}
    ' "$rustc" > "$rustc.tmp"
    cp "$rustc.tmp" "$rustc"
    local record="$root/logs/$name" rc=0
    (
        cd "$root/downstream" || exit 1
        bazel --ignore_all_rc_files --max_idle_secs=100 --output_base="$root/ob-down" build --jobs=3 \
            --platform_suffix=Link --experimental_output_paths=strip --spawn_strategy=sandboxed \
            --disk_cache="$root/cache-link" --override_repository="rules_rust=$repo" \
            --execution_log_json_file="$record.json" --noshow_progress //:check
    ) > "$record.log" 2>&1 || rc=$?
    [[ "$root/ob-down/external/rules_rs++rules_rust+rules_rust" -ef "$repo" ]]
    if [[ "$name" == LinkString ]]; then
        [[ "$rc" != 0 ]]
        grep -E 'linker .*cc_wrapper.sh.* not found' "$record.log"
    else
        [[ "$rc" == 0 ]]
        "$root/downstream/bazel-bin/check" | grep -Fx 'confirmed manifest_path_probe'
    fi
}
run LinkString 2ea8d0ade
run LinkFile 1c4aac601
jq -ne --slurpfile before "$root/logs/LinkString.json" --slurpfile after "$root/logs/LinkFile.json" '
    def check: map(select(.targetLabel=="//:check" and .mnemonic=="Rustc")) |
        if length == 1 then first else error("missing or duplicate check") end;
    ($before|check) as $a | ($after|check) as $b |
    ($b.commandArgs - $a.commandArgs) as $changes |
    $a.inputs == $b.inputs and $a.environmentVariables == $b.environmentVariables and
    ($changes|length) == 1 and ($changes[0]|startswith("--codegen=linker=bazel-out/cfg/")) and
    any($b.inputs[]; .path == ($changes[0]|ltrimstr("--codegen=linker=")))'
