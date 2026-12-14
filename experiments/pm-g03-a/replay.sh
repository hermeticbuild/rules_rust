#!/usr/bin/env bash
# Darwin. Replay the expected working builds, compiler errors and silent regression.
set -euo pipefail
export USE_BAZEL_VERSION=9.3.1
probe=$(cd "$(dirname "$0")" && pwd -P)
parent=2ea8d0ade7437669b56f41d407a8598669447ffe
root=$(mktemp -d /tmp/g03a.XXXXXXXX)
echo "$root"
mkdir "$root"/{rules_rust-main,tmp-a,tmp-b,logs}
git -C "$probe/../.." archive "$parent" | tar -xf - -C "$root/rules_rust-main"
cp -R "$probe/fixture" "$root/direct"
cd "$root"
for f in direct/{MODULE.bazel.in,BUILD.bazel.in,diamond/BUILD.bazel.in}; do
  cp "$f" "${f%.in}"
done
for tree in selected recursive; do
  cp -R rules_rust-main "$tree"
  git -C "$tree" apply "$probe/$tree.patch"
done
cp -R selected always_metadata
sed -i '' 's/map_each = _probe_metadata if use_metadata else _probe_full,/map_each = _probe_metadata,/' always_metadata/rust/private/rustc.bzl
cd direct
log="$root/logs"

build_case() {
  local name=$1 tree=$2 base=$3 cache=$4 suffix=$5 mode=$6
  shift 6
  echo "$name"
  TMPDIR="$root/tmp-${CLIENT:-a}" bazel --ignore_all_rc_files --max_idle_secs=60 \
    --output_base="$root/ob-$base" build --experimental_output_paths="$mode" \
    --platform_suffix="$suffix" --spawn_strategy=sandboxed --jobs=2 \
    --disk_cache="$root/cache-$cache" --execution_log_json_file="$log/$name.json" \
    --override_repository=rules_rust="$root/$tree" --noshow_progress --keep_going \
    --@rules_rust//rust/settings:pipelined_compilation \
    '--modify_execution_info=^Rustc(Metadata)?$=+supports-path-mapping' "$@" \
    > "$log/$name.log" 2>&1
}

check_pair() {
  local got order
  for order in lr rl; do
    got=$(bazel-bin/diamond/"${1}_$order")
    echo "${1}_$order $got"
    [[ "$got" == "$2" ]]
  done
}

# Decode what rustc emitted. RUSTC_BOOTSTRAP applies only to this inspection.
inspect() {
  local path="$root/ob-$2/execroot/_main" compiler
  compiler=$(find "$path/bazel-out" -type l -path '*/rust_toolchain/bin/rustc' -print -quit)
  "$compiler" --version > "$log/rustc.txt"
  jq -r --arg label "//diamond:$3" 'select(.targetLabel == $label) |
    [.mnemonic, .listedOutputs[0]] | @tsv' "$log/$1.json" |
  while read -r action file; do
    RUSTC_BOOTSTRAP=1 "$compiler" -Zls=root "$path/$file" |
      awk -v action="$action" '/^hash / { print $4, $2, action }'
  done | sort > "$log/$1-$3.ids"
  cat "$log/$1-$3.ids"
  [[ $(awk '{print $1}' "$log/$1-$3.ids" | sort -u | wc -l) -eq $4 ]]
}

cases=(generated data_only by_feature by_dep nested nested_feature by_alias by_env counter hand)
labels=()
for group in "${cases[@]}"; do
  labels+=("//diamond:${group}_lr" "//diamond:${group}_rl")
done

matrix() {
  local name=$1 tree=$2 suffix=$3 failures=$4 counter=$5 ids=$6
  local n=0 group rc=0
  build_case "$name" "$tree" a "$tree" "$suffix" strip "${labels[@]}" || rc=$?
  for group in "${cases[@]}"; do
    if [[ " $failures " == *" $group "* ]]; then
      for order in lr rl; do
        grep -q "Compiling Rust bin //diamond:${group}_$order (Rustc) failed" "$log/$name.log"
        n=$((n+1))
      done
    elif [[ "$group" == counter ]]; then
      check_pair counter "$counter"
    else
      check_pair "$group" '11 22'
    fi
  done
  [[ $rc == 1 && $(grep -c 'colliding StableCrateId' "$log/$name.log") -eq $n ]]
  inspect "$name" a counter "$ids"
}
matrix Parent rules_rust-main A 'hand' '0 0' 2
matrix Selected selected B 'hand' '0 1' 1
matrix Recursive recursive C 'generated data_only nested hand' '0 1' 1
build_case Explicit selected a explicit D strip --define=probe_disambiguator=enabled //diamond:counter_lr //diamond:counter_rl
check_pair counter '0 0'

build_case OffParent rules_rust-main b off H off //diamond:counter_lr //diamond:counter_rl
check_pair counter '0 0'
if build_case OffSelected selected b off H off //diamond:counter_lr //diamond:counter_rl; then exit 1; fi
[[ $(grep -c 'colliding StableCrateId' "$log/OffSelected.log") == 2 ]]
inspect OffSelected b counter 1

# Test the archived predicate for a linking consumer.
build_case PluginParent rules_rust-main a plugin G strip //diamond:plugin
build_case PluginSelected selected a plugin G strip //diamond:plugin
if build_case PluginAlways always_metadata a plugin G strip //diamond:plugin; then exit 1; fi
grep -q 'reading metadata input .*_meta.rlib: No such file' "$log/PluginAlways.log"

# Same target requested both directly and under a suffix-only transition.
sed 's,//diamond:flavor,//command_line_option:platform_suffix,g' "$probe/fixture/diamond/variants.bzl" > diamond/variants.bzl
for tree in rules_rust-main selected; do
  build_case "Suffix-$tree" "$tree" a suffix S strip //diamond:counter_lr //diamond:counter_rl
  if [[ "$tree" == selected ]]; then check_pair counter '0 1'; else check_pair counter '0 0'; fi
done
for suffix in one two; do
  bazel --ignore_all_rc_files --max_idle_secs=60 --output_base="$root/ob-a" \
    cquery --experimental_output_paths=strip --platform_suffix="$suffix" --jobs=2 \
    --override_repository=rules_rust="$root/rules_rust-main" --noshow_progress \
    --@rules_rust//rust/settings:pipelined_compilation \
    '--modify_execution_info=^Rustc(Metadata)?$=+supports-path-mapping' \
    'filter("^//diamond:counter$",deps(//diamond:counter_lr,3)) + //diamond:counter + //diamond:counter_lr' \
    --output=jsonproto > "$root/logs/Config-$suffix.json"
done
cp "$probe/fixture/diamond/variants.bzl" diamond/variants.bzl

# The outer crate must use the same selected inner artifact in both actions.
nested=(//diamond:nested_lr //diamond:nested_rl)
sed '/name = "inner",/a\
    disable_pipelining = True,
' "$probe/fixture/diamond/BUILD.bazel.in" > diamond/BUILD.bazel
build_case Mixed selected a mixed M strip "${nested[@]}"
check_pair nested '11 22'
cp "$probe/fixture/diamond/BUILD.bazel.in" diamond/BUILD.bazel
build_case Full selected a full N strip --@rules_rust//rust/settings:pipelined_compilation=false "${nested[@]}"
check_pair nested '11 22'
inspect Mixed a nested 2
inspect Full a nested 2

for mode in strip off; do
  first=Q
  cold=a
  if [[ "$mode" == off ]]; then first=R; cold=b; fi
  build_case "Prime-$mode" selected "p-$mode" "mixed-$mode" "$first" "$mode" //diamond:nested_left
  CLIENT=b build_case "Resume-$mode" selected "r-$mode" "mixed-$mode" R "$mode" "${nested[@]}"
  check_pair nested '11 22'
  build_case "Cold-$mode" selected "$cold" "cold-$mode" R "$mode" "${nested[@]}"
  check_pair nested '11 22'
  # A cache hit need not materialize its intermediate rlib. Compare digests in
  # check.jq, then decode the identical outputs of the independent cold build.
  inspect "Cold-$mode" "$cold" nested 2
done

for tree in rules_rust-main selected; do
  for s in P U; do
    build_case "Cost-$tree-$s" "$tree" a cost "$s" strip //diamond:nested_left //diamond:data_only_left
  done
  build_case "Unrelated-$tree" "$tree" p-strip cost U strip --define=unused=9 //diamond:nested_left //diamond:data_only_left
done
build_case Warm selected a cold-strip T strip "${nested[@]}"
check_pair nested '11 22'
sed 's/":two": "22",/":two": "33",/' "$probe/fixture/diamond/BUILD.bazel.in" > diamond/BUILD.bazel
sed 's/(11, 22)/(11, 33)/' "$probe/fixture/diamond/main.rs" > diamond/main.rs
build_case Edit selected a cold-strip V strip "${nested[@]}"
check_pair nested '11 33'
jq -ner -f "$probe/check.jq" "$log"/*.json
echo "Expected observations reproduced in $log."
