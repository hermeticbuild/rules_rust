#!/usr/bin/env bash
# Darwin. Reproduce expected failures too. Keep all exports and logs for inspection.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(mktemp -d /tmp/g03b.XXXXXXXX)
root=$(cd "$root" && pwd -P)
echo "$root"
cd "$probe/../.."
mkdir "$root"/{temp,logs,direct,base,own,trial,saved}
git archive 2ea8d0ade7437669b56f41d407a8598669447ffe | tar -xf - -C "$root/base"
git archive 54a1c746266964dfe2416530d34e46b4b8ea1395 | tar -xf - -C "$root/own"
git archive 04d8a2f219a1e6f4002e0cbfecccd1216901c253 | tar -xf - -C "$root/trial"
git archive b4c17d10309175a3cbc15c343aed10d886c159d4 g02/b/{MODULE.bazel.in,double,edge} |
    tar -xf - --strip-components=2 -C "$root/direct"
cp -R "$probe/extra" "$root/direct/"
cd "$root/trial"
git apply "$probe/bindings.diff"
cp "$probe/cargo_records.rs" util/process_wrapper/
cp "$probe/cargo_records.rs" cargo/private/cargo_build_script_runner/
cp -R "$root/trial" "$root/project"
cd "$root/project"
git apply "$probe/projection.diff"
# Match the experimental writer mnemonic used for diagnostic layout selection.
sed -i '' 's/mnemonic = "CargoBuildScriptRun",/mnemonic = "G03Writer" if ctx.label.name == "writer" else "CargoBuildScriptRun",/' \
    "$root/own/cargo/private/cargo_build_script.bzl"
cd "$root/direct"
sed 's@../rules_rust-main@../base@' MODULE.bazel.in > MODULE.bazel
for p in edge double extra; do cp "$p/BUILD.bazel.in" "$p/BUILD.bazel"; done
export TMPDIR="$root/temp" USE_BAZEL_VERSION=9.3.1

build() {
    local tag=$1 version=$2 base=$3 mode=$4 suffix=$5 cache=$6 names=$7
    shift 7
    echo "$tag"
    bazel --ignore_all_rc_files --output_base="$root/ob-$base" --max_idle_secs=120 build \
        --jobs=2 --spawn_strategy=sandboxed --disk_cache="$root/cache-$cache" \
        --experimental_output_paths="$mode" --platform_suffix="$suffix" \
        --override_repository="rules_rust=$root/$version" \
        "--modify_execution_info=^($names)"'$=+supports-path-mapping' \
        --execution_log_json_file="$root/logs/$tag.json" --noshow_progress \
        --keep_going "$@" >"$root/logs/$tag.log" 2>&1 ||
        { tail -12 "$root/logs/$tag.log"; return 1; }
}

old=(//edge:legacy //edge:custom_reader //double:lr //double:rl //extra:supplied)
check_old() {
    [[ $(cat bazel-bin/edge/reader.out_dir/token) == '${out_dir}' ]]
    for order in lr rl; do
        [[ $(cat "bazel-bin/double/$order.out_dir/joined") == 'one two' ]]
    done
    [[ $(bazel-bin/edge/forward) == forwarded ]]
}

build Main base on strip F main None "${old[@]}" //edge:forward //extra:old_reader
check_old
[[ $(cat bazel-bin/extra/old_reader.txt) == original ]]
cp bazel-bin/edge/{writer.depenv,reader.env} "$root/saved/"
cp bazel-bin/extra/writer.depenv "$root/saved/extra.depenv"
if build Escapes base on strip F main None //extra:app; then exit 1; fi
grep -Fq 'DEP_ORIGINAL_TWO=end' "$root/logs/Escapes.log"

mixed='G03Writer|Rustc(Metadata)?'
if build Own own on strip F own "$mixed" //edge:forward //edge:custom_reader //double:lr //double:rl; then exit 1; fi
grep -Fq 'Wrong environment file format' "$root/logs/Own.log"
grep -Fq 'darwin_arm64-fastbuild-F/bin/edge/writer.out_dir/value.h' "$root/logs/Own.log"
jq -es 'any(.[]; .targetLabel=="//edge:forward" and any(.inputs[]; .path=="bazel-out/cfg/bin/edge/writer.out_dir/value.h"))' "$root/logs/Own.json"

if build Legacy trial on strip F legacy "$mixed" //extra:old_reader; then exit 1; fi
grep -Fq 'bazel-out/cfg/bin/extra/writer.out_dir/key=42.h: No such file' "$root/logs/Legacy.log"
jq -es 'any(.[]; .mnemonic=="OldReader" and any(.inputs[]; .path=="bazel-out/darwin_arm64-fastbuild-F/bin/extra/writer.out_dir/key=42.h"))' "$root/logs/Legacy.json"

build Internal project on strip F project "$mixed" //edge:forward //extra:app "${old[@]}"
check_old
[[ $(bazel-bin/extra/app) == original ]]
jq -es 'all(.[]; .mnemonic!="LegacyDepEnv")' "$root/logs/Internal.json"
build Public project on strip F project "$mixed" //extra:old_reader
[[ $(cat bazel-bin/extra/old_reader.txt) == original ]]
cmp "$root/saved/extra.depenv" bazel-bin/extra/writer.depenv
grep -Fq 'bazel-out/cfg/bin/extra/writer.out_dir/key=42.h' bazel-bin/extra/writer.depenv.raw
jq -es '(map(select(.mnemonic=="LegacyDepEnv" and .runner=="darwin-sandbox"))|length)==1' "$root/logs/Public.json"

source "$probe/layouts.sh"
source "$probe/relay.sh"
echo "Reproduced both variants and the compatibility limits in $root"
