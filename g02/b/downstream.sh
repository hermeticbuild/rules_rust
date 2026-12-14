#!/usr/bin/env bash
# Run with a local rules_rs clone containing the indicated commit.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(mktemp -d /tmp/g02b-down.XXXXXXXX)
root=$(cd "$root" && pwd -P)
echo "$root"
mkdir "$root/rules_rs-main" "$root/logs" "$root/temp"
git -C "${1:?Provide the rules_rs checkout}" archive 1e9079dab900461a5a6933c8c2794e834b1fdaa7 | tar -xf - -C "$root/rules_rs-main"
cp -R "$probe/downstream" "$root/"
cd "$root/downstream"
cp -R "$root/rules_rs-main/test/cargo_manifest_path_env" .
cp BUILD.bazel.in BUILD.bazel
cp MODULE.bazel.in MODULE.bazel
export TMPDIR="$root/temp" USE_BAZEL_VERSION=9.3.1
for source in main own; do
    case "$source" in
        main) rev=2ea8d0ade7437669b56f41d407a8598669447ffe ;;
        own) rev=54a1c746266964dfe2416530d34e46b4b8ea1395 ;;
    esac
    mkdir "$root/$source"
    git -C "$probe/../.." archive "$rev" | tar -xf - -C "$root/$source"
    # Isolate a single library so a bootstrap or final linker cannot mask its reuse.
    sed -i '' '/# execution_requirements = {"supports-path-mapping": ""} if args.supports_path_mapping/s/# execution_requirements.*/execution_requirements = {"supports-path-mapping": ""} if ctx.label.name == "manifest_path_probe" else {},/' "$root/$source/rust/private/rustc.bzl"
    for suffix in A B; do
        record="$root/logs/$source$suffix"
        base="$root/ob-$suffix"
        bazel --ignore_all_rc_files --max_idle_secs=120 --output_base="$base" build \
            --experimental_output_paths=strip --platform_suffix="$suffix" --jobs=3 \
            --spawn_strategy=sandboxed --disk_cache="$root/cache-$source" \
            --override_repository="rules_rust=$root/$source" \
            --execution_log_json_file="$record.json" --noshow_progress //:check \
            >"$record.log" 2>&1 || { tail -16 "$record.log"; exit 1; }
        test "$base/external/rules_rs++rules_rust+rules_rust" -ef "$root/$source"
        [[ $(bazel-bin/check) == 'confirmed manifest_path_probe' ]]
        jq -es '
            map(select(.mnemonic=="Rustc" and (.targetLabel|endswith(":manifest_path_probe")))) |
            if length != 1 or (.[0].commandArgs[0] | startswith("bazel-out/cfg/") | not) then error("missing mapped library")
            else .[0] | [.listedOutputs[0],.runner,.digest.hash,.actualOutputs[0].digest.hash] end
        ' "$record.json" | tee "$record.summary"
    done
    jq -es --arg source "$source" '
        .[0][0] != .[1][0] and .[0][1] == "darwin-sandbox"
        and (.[0][3] != null) and (.[0][3] == .[1][3])
        and (if $source == "main" then (.[1][1]=="darwin-sandbox" and .[0][2] != .[1][2])
             else (.[1][1]=="disk cache hit" and .[0][2] == .[1][2]) end)
    ' "$root/logs/${source}A.summary" "$root/logs/${source}B.summary"
done
