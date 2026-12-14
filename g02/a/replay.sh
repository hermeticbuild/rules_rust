#!/usr/bin/env bash
# Darwin G0.2 investigation only. Run in the rules_rust checkout containing this file.
set -euo pipefail
export USE_BAZEL_VERSION=9.3.1
probe=$(cd "$(dirname "$0")" && pwd -P)
parent=2ea8d0ade7437669b56f41d407a8598669447ffe
root=$(mktemp -d /tmp/g02a.XXXXXXXX)
echo "$root"
mkdir "$root"/{rules_rust-main,tmp-a,tmp-b,logs}
git -C "$probe/../.." archive "$parent" | tar -xf - -C "$root/rules_rust-main"
cp -R "$probe/fixture" "$root/direct"
cd "$root"
for f in direct/{MODULE.bazel.in,BUILD.bazel.in,diamond/BUILD.bazel.in}; do
  cp "$f" "${f%.in}"
done
for name in short choices bytes both; do
  cp -R rules_rust-main "$name"
  if [[ "$name" == short || "$name" == choices ]]; then
    git -C "$name" apply --include=rust/private/utils.bzl "$probe/input-bytes.patch"
  else
    git -C "$name" apply "$probe/input-bytes.patch"
  fi
  if [[ "$name" == choices || "$name" == both ]]; then
    git -C "$name" apply "$probe/choices.patch"
  fi
done

cd direct
build_case() {
  local name=$1 tree=$2 base=$3 cache=$4 suffix=$5 mode=$6
  shift 6
  echo "$name"
  TMPDIR="$root/tmp-${CLIENT:-a}" bazel --ignore_all_rc_files --max_idle_secs=180 \
    --output_base="$root/ob-$base" build --experimental_output_paths="$mode" \
    --platform_suffix="$suffix" --spawn_strategy=sandboxed --jobs=3 \
    --disk_cache="$root/cache-$cache" --execution_log_json_file="$root/logs/$name.json" \
    --override_repository=rules_rust="$root/$tree" --noshow_progress --keep_going \
    --@rules_rust//rust/settings:pipelined_compilation \
    '--modify_execution_info=^Rustc(Metadata)?$=+supports-path-mapping' "$@" \
    > "$root/logs/$name.log" 2>&1 || return 1
}
run_check() {
  local got
  got=$(bazel-bin/"$1")
  echo "$1 $got"
  [[ "$got" == "$2" ]]
}
diagnose() {
  local name=$1 tree=$2 suffix=$3 failures=$4
  shift 4
  local labels=() cases=(generated data_only by_feature by_dep nested hand)
  for group in "${cases[@]}"; do
    labels+=("//diamond:${group}_lr" "//diamond:${group}_rl")
  done
  local rc=0 n=0
  build_case "$name" "$tree" a "$tree" "$suffix" strip "$@" "${labels[@]}" || rc=$?
  for group in "${cases[@]}"; do
    for order in lr rl; do
      if [[ " $failures " == *" $group "* ]]; then
        grep -q "Compiling Rust bin //diamond:${group}_${order} (Rustc) failed" "$root/logs/$name.log"
        n=$((n+1))
      else
        run_check "diamond/${group}_${order}" '11 22'
      fi
    done
  done
  [[ $(grep -c 'colliding StableCrateId' "$root/logs/$name.log") -eq $n ]]
  if [[ $n == 0 ]]; then [[ $rc == 0 ]]; else [[ $rc == 1 ]]; fi
}
for mode in strip off; do
  first=Q
  [[ "$mode" == strip ]] || first=R
  build_case "Prime-$mode" bytes b "mixed-$mode" "$first" "$mode" //:middle
  CLIENT=b build_case "Resume-$mode" bytes a "mixed-$mode" R "$mode" //:client
  run_check client '47 7'
  if [[ "$mode" == strip ]]; then
    build_case Cold-strip bytes b cold-strip R strip //:client
    run_check client '47 7'
  fi
done
build_case Warm bytes a cold-strip T strip //:client
run_check client '47 7'

diagnose Parent rules_rust-main A 'hand'
diagnose Short short S 'generated data_only by_feature by_dep nested hand'
diagnose Analysis choices Y 'generated data_only nested hand'
diagnose Bytes bytes P 'by_feature by_dep nested hand'
diagnose Enriched both Z 'nested hand'
diagnose Explicit short D '' --define=probe_disambiguator=enabled
diagnose ExplicitWarm short E '' --define=probe_disambiguator=enabled
build_case ConfigB rules_rust-main b raw B strip --nobuild //diamond:generated_lr
build_case ConfigDefine rules_rust-main b raw B strip --nobuild --define=unused=9 //diamond:generated_lr

for mode in strip off; do
  name="Link-$mode"
  if build_case "$name" rules_rust-main b link H "$mode" //:shared //:direct; then exit 1; fi
  [[ $(grep -c "unknown argument '-G02_HOST_ONLY'" "$root/logs/$name.log") == 2 ]]
done
for v in 9 13; do
  sed "s/\":optimized\": \"9\"/\":optimized\": \"$v\"/" "$probe/fixture/BUILD.bazel.in" > BUILD.bazel
  build_case "Asset$v" rules_rust-main b host H strip //:both //:both_fallback
  run_check both "41 29 $v"
  run_check both_fallback "41 29 $v"
done

# Additional controls in a separate workspace and output base.
mkdir "$root/supplement"
cp -R "$probe/fixture/." "$root/supplement"
cd "$root/supplement"
for f in MODULE.bazel.in BUILD.bazel.in diamond/BUILD.bazel.in; do cp "$f" "${f%.in}"; done
build_case FreshOff bytes c fresh-off R off //:client
run_check client '47 7'
sed '/name = "inner",/a\
    disable_pipelining = True,
' "$probe/fixture/diamond/BUILD.bazel.in" > diamond/BUILD.bazel
build_case Mixed rules_rust-main c mixed M strip //diamond:nested_lr //diamond:nested_rl
run_check diamond/nested_lr '11 22'
run_check diamond/nested_rl '11 22'
cp "$probe/fixture/diamond/BUILD.bazel.in" diamond/BUILD.bazel
build_case Full rules_rust-main c full N strip --@rules_rust//rust/settings:pipelined_compilation=false //diamond:nested_lr //diamond:nested_rl
run_check diamond/nested_lr '11 22'
run_check diamond/nested_rl '11 22'
sed '/name = "with_script",/,/^)/{ /deps = \["emit"\],/d; }' "$probe/fixture/BUILD.bazel.in" > BUILD.bazel
if build_case RemovedHost rules_rust-main c removed K off //:shared //:direct; then exit 1; fi
[[ $(grep -c "unknown argument '-G02_HOST_ONLY'" "$root/logs/RemovedHost.log") == 1 ]]
test -f bazel-bin/libshared.dylib
cp "$probe/fixture/BUILD.bazel.in" BUILD.bazel
jq -ner -f "$probe/cache.jq" "$root"/logs/*.json
echo "Expected successes and counterexamples reproduced. Inspect $root/logs."
