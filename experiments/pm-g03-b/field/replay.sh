#!/usr/bin/env bash
# Focused follow-up to ../replay.sh. Run independently from any working directory.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(mktemp -d /tmp/g03bfield.XXXXXXXX)
root=$(cd "$root" && pwd -P)
echo "$root"
cd "$probe/../../.."
mkdir "$root"/{temp,logs,direct,base,project}
git archive 2ea8d0ade7437669b56f41d407a8598669447ffe | tar -xf - -C "$root/base"
git archive 04d8a2f219a1e6f4002e0cbfecccd1216901c253 | tar -xf - -C "$root/project"
git archive b4c17d10309175a3cbc15c343aed10d886c159d4 g02/b/{MODULE.bazel.in,double,edge} |
    tar -xf - --strip-components=2 -C "$root/direct"
cd "$root/project"
git apply "$probe/../bindings.diff"
cp "$probe/../cargo_records.rs" util/process_wrapper/
cp "$probe/../cargo_records.rs" cargo/private/cargo_build_script_runner/
git apply "$probe/../projection.diff"
cp -R "$root/project" "$root/explicit"
cd "$root/explicit"
git apply "$probe/explicit.diff"

cd "$root/direct"
sed 's@../rules_rust-main@../base@' MODULE.bazel.in > MODULE.bazel
for p in edge double; do cp "$p/BUILD.bazel.in" "$p/BUILD.bazel"; done
git apply "$probe/adjacent.diff"
cp -R "$probe/../extra" .
cp double/variants.bzl extra/
# Unchanged relay on both metadata edges. Two ordinary data files in deliberate order.
{
    echo 'load(":variants.bzl", "choose")'
    sed -e 's/link_deps = \["lib"\]/link_deps = ["through_lib"]/' \
        -e 's/link_deps = \["bridge"\]/link_deps = ["through_bridge"]/' \
        -e 's/srcs = \["writer.rs"\],/srcs = ["writer.rs"], data = ["supplied.env", "lib.rs"],/' \
        extra/BUILD.bazel.in
    cat "$probe/../relays.bzl.in"
} > extra/BUILD.bazel

export TMPDIR="$root/temp" USE_BAZEL_VERSION=9.3.1
run_case() {
    local tag=$1 version=$2 command=$3 base=baseline opt=None
    shift 3
    if [[ $version != base ]]; then opt='G03Writer|Rustc(Metadata)?'; fi
    if [[ $version == explicit ]]; then base=explicit; fi
    echo "$tag"
    bazel --ignore_all_rc_files --output_base="$root/ob-$base" --max_idle_secs=120 "$command" \
        --jobs=2 --spawn_strategy=sandboxed --disk_cache="$root/cache-$version" \
        --experimental_output_paths=strip --platform_suffix=X --noshow_progress \
        --override_repository="rules_rust=$root/$version" \
        "--modify_execution_info=^($opt)"'$=+supports-path-mapping' \
        --execution_log_json_file="$root/logs/$tag.json" "$@" \
        >"$root/logs/$tag.txt" 2>"$root/logs/$tag.log" ||
        { tail -12 "$root/logs/$tag.log"; return 1; }
}

old=(//edge:legacy //edge:custom_reader //double:lr //double:rl //extra:supplied //edge:forward)
check_old() {
    [[ $(bazel-bin/edge/forward) == forwarded ]]
    [[ $(cat bazel-bin/edge/reader.out_dir/token) == '${out_dir}' ]]
    for order in lr rl; do
        [[ $(cat "bazel-bin/double/$order.out_dir/joined") == 'one two' ]]
    done
}

run_case Main base build "${old[@]}" //extra:old_reader
check_old
[[ $(cat bazel-bin/extra/old_reader.txt) == original ]]
cp bazel-bin/extra/writer.depenv "$root/main.depenv"

if run_case Guess project build //edge:custom_reader; then exit 1; fi
grep -Fq 'left: "wrong-neighbor"' "$root/logs/Guess.log"
jq -es 'any(.[]; .targetLabel=="//edge:custom_reader"
  and any(.inputs[]; .path | endswith("/provided.env.raw"))
  and all(.inputs[]; .path | endswith("/provided.env") | not))' "$root/logs/Guess.json"

run_case Internal explicit build "${old[@]}" //extra:app
check_old
[[ $(bazel-bin/extra/app) == original ]]
jq -es '
  def pick($label): map(select(.targetLabel==$label)) |
    if length==1 then .[0] else error("missing spawn " + $label) end;
  def ran($label;$mapped): pick($label) | .runner=="darwin-sandbox"
    and ((.commandArgs[0] | startswith("bazel-out/cfg/"))==$mapped);
  all(.[]; .mnemonic!="LegacyDepEnv")
  and ran("//extra:writer";true) and ran("//extra:first";false)
  and ran("//extra:second";false) and ran("//extra:app";true)
  and (pick("//edge:custom_reader") |
       any(.inputs[]; .path | endswith("/provided.env"))
       and all(.inputs[]; .path | contains("/provided.env.raw") | not))
  and (pick("//extra:app") |
       any(.inputs[]; .path=="bazel-out/cfg/bin/extra/writer.out_dir/key=42.h")
       and any(.inputs[]; .path=="bazel-out/cfg/bin/extra/first.out_dir/key=42.h")
       and any(.inputs[]; .path | endswith("/second.depenv.raw.bindings"))
       and all(.inputs[]; .path | endswith(".depenv.raw") | not))
' "$root/logs/Internal.json"

run_case Public explicit build //extra:old_reader
cmp "$root/main.depenv" bazel-bin/extra/writer.depenv
[[ $(cat bazel-bin/extra/old_reader.txt) == original ]]
jq -es 'map(.mnemonic) | sort == ["LegacyDepEnv","OldReader"]' "$root/logs/Public.json"

for version in base explicit; do
    run_case "Data-$version" "$version" cquery \
        'set(//extra:writer //extra:first //extra:second //edge:external //edge:supplied //extra:provided)' \
        --output=starlark \
        --starlark:expr='[(str(target.label),key,[f.basename for f in p.build_script_data.to_list()],hasattr(p,"_cargo_records")) for key,p in providers(target).items() if key.endswith("%BuildInfo")]'
    sort -u "$root/logs/Data-$version.txt" > "$root/$version.data"
done
grep -Fq '["supplied.env", "lib.rs"], True' "$root/explicit.data"
grep -Fq '["provided.env.raw.bindings", "provided.env.raw"], False' "$root/explicit.data"
[[ $(grep -c 'True' "$root/explicit.data") == 3 ]]
[[ $(grep -c 'False' "$root/explicit.data") == 3 ]]
sed 's/, True)/, False)/' "$root/explicit.data" | cmp "$root/base.data" -
echo "Reproduced the neighboring-file failure and checked explicit provenance in $root"
