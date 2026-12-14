#!/usr/bin/env bash
# Darwin-only G0.2 experiment. A successful replay confirms known failures too.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(mktemp -d /tmp/g02b.XXXXXXXX)
root=$(cd "$root" && pwd -P)
echo "$root"
cd "$probe"
for pair in rules_rust-main:2ea8d0ade7437669b56f41d407a8598669447ffe \
            startup:04d8a2f219a1e6f4002e0cbfecccd1216901c253 \
            own:54a1c746266964dfe2416530d34e46b4b8ea1395 \
            marker:0073c449d9cb786c11f1c93fa58dc4b3739c2a66; do
    mkdir "$root/${pair%:*}"
    git -C "$probe/../.." archive "${pair#*:}" | tar -xf - -C "$root/${pair%:*}"
done
mkdir "$root/logs" "$root/temp" "$root/direct"
cp MODULE.bazel.in "$root/direct/MODULE.bazel"
cp -R native edge double "$root/direct/"
cd "$root/direct"
for pkg in native edge double; do cp "$pkg/BUILD.bazel.in" "$pkg/BUILD.bazel"; done
# Split the writer mnemonic so each side can independently opt in.
sed -i '' 's/mnemonic = "CargoBuildScriptRun",/mnemonic = "G02Writer" if ctx.label.name == "writer" else "CargoBuildScriptRun",/' "$root/own/cargo/private/cargo_build_script.bzl"
export TMPDIR="$root/temp" USE_BAZEL_VERSION=9.3.1
build_case() {
    local tag=$1 base=$2 cache=$3 suffix=$4 mode=$5 rust=$6 opt=$7
    shift 7
    echo "$tag"
    bazel --ignore_all_rc_files --max_idle_secs=120 --output_base="$root/ob-$base" build \
        --experimental_output_paths="$mode" --platform_suffix="$suffix" \
        --spawn_strategy=sandboxed --disk_cache="$root/cache-$cache" --jobs=3 \
        --override_repository="rules_rust=$root/$rust" \
        "--modify_execution_info=^($opt)"'$=+supports-path-mapping' \
        --execution_log_json_file="$root/logs/$tag.json" --noshow_progress --keep_going "$@" \
        >"$root/logs/$tag.log" 2>&1 || { tail -12 "$root/logs/$tag.log"; return 1; }
}
expect_failure() {
    local pattern=$1 tag=$2
    shift
    if build_case "$@"; then echo "Missing expected failure in $tag"; exit 1; fi
    grep -Fq "$pattern" "$root/logs/$tag.log"
}
expect_value() {
    local actual
    actual=$(bazel-bin/native/app)
    echo "$actual"
    [[ "$actual" == "$1" ]]
}

reader='CargoBuildScriptRun|Rustc(Metadata)?'
both="$reader|G02Writer"
edge=(//edge:legacy //edge:custom_reader //edge:forward)
relay=(//double:lr //double:rl)
build_case MainOff off off A off rules_rust-main None "${edge[@]}" "${relay[@]}"
[[ $(cat bazel-bin/edge/reader.out_dir/token) == '${out_dir}' ]]
bazel-bin/edge/forward
for order in lr rl; do [[ $(cat "bazel-bin/double/$order.out_dir/joined") == 'one two' ]]; done
expect_failure 'Error running rustc to get target information' StartupFailure on on A strip rules_rust-main CargoBuildScriptRun //native:writer
build_case Startup on on B strip startup CargoBuildScriptRun //native:writer
grep -Fq '${bazel-out/cfg/' bazel-bin/native/writer.linksearchpaths

for mix in 00 01 10 11; do
    case "$mix" in
        00) opt=None ;;
        01) opt="$reader" ;;
        10) opt=G02Writer ;;
        11) opt="$both" ;;
    esac
    build_case "Mix$mix" on "$mix" "Q$mix" strip own "$opt" //native:app
    expect_value '17 53'
    jq -es --arg mix "$mix" '
        def ran($target;$pos):
            [.[] | select(.targetLabel == ("//native:" + $target))] |
            length == 1 and (.[0] | .runner == "darwin-sandbox" and .cacheHit == false
            and ((.commandArgs[0] | startswith("bazel-out/cfg/")) == ($mix[$pos:$pos+1] == "1")));
        ran("writer";0) and ran("reader";1) and ran("app";1) and ran("carrier";1)
    ' "$root/logs/Mix$mix.json"
done
sed -i '' 's/PROBE 17/PROBE 19/' native/writer.rs
build_case Header on 11 Q11 strip own "$both" //native:app
expect_value '19 53'
sed -i '' 's/return 53/return 59/' native/writer.rs
build_case Symbol on 11 Q11 strip own "$both" //native:app
expect_value '19 59'
cp "$probe/native/writer.rs" native/writer.rs
build_case Revert on 11 Q11 strip own "$both" //native:app
expect_value '17 53'

build_case Pair on pair A strip own "$both" "${relay[@]}"
for order in lr rl; do [[ $(cat "bazel-bin/double/$order.out_dir/joined") == 'one two' ]]; done
build_case Prime on prime P strip own "$both" //native:writer
build_case Resume fresh prime Q strip own "$both" //native:app
expect_value '17 53'
jq -es --slurpfile prime "$root/logs/Prime.json" '
    def pick($label): map(select(.targetLabel == $label)) | if length == 1 then .[0] else error("missing spawn") end;
    (pick("//native:writer") | .runner == "disk cache hit" and .digest.hash == ($prime | pick("//native:writer").digest.hash))
    and (pick("//native:reader") | .runner == "darwin-sandbox" and .cacheHit == false)
' "$root/logs/Resume.json"

expect_failure 'Wrong environment file format' External off off B off own None //edge:custom_reader
build_case Literal off off B off own None //edge:legacy //edge:forward
bazel-bin/edge/forward
grep -Fq 'bazel-out/' bazel-bin/edge/reader.out_dir/token
expect_failure 'couldn'\''t read' Forward on forward F strip own 'Rustc(Metadata)?|G02Writer' //edge:forward //edge:reader
grep -Fq 'darwin_arm64-fastbuild-F/bin/edge/writer.out_dir/value.h' "$root/logs/Forward.log"
jq -es 'any(.[]; .targetLabel=="//edge:forward" and any(.inputs[]; .path=="bazel-out/cfg/bin/edge/writer.out_dir/value.h"))' "$root/logs/Forward.json"

for mode in off strip; do
    build_case "Origin$mode" "$mode" marker H "$mode" marker "$reader" "${edge[@]}" //native:app
    [[ $(cat bazel-bin/edge/reader.out_dir/token) == '${out_dir}' ]]
    expect_value '17 53'
    bazel-bin/edge/forward
    expect_failure 'No such file or directory' "Relay$mode" "$mode" marker H "$mode" marker "$reader" "${relay[@]}"
done
echo "Reproduced both successful handoffs and known failures in $root/logs"
