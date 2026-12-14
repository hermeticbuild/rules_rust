#!/usr/bin/env bash
# Run in a checkout with the three diagnostic refs fetched. No worktree edits.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
cd "$probe"
parent=2ea8d0ade7437669b56f41d407a8598669447ffe
a=aab244edf5a5c4de1d28ae2c52119791f7510418
b=54a1c746266964dfe2416530d34e46b4b8ea1395
c=1ab213da719a01039577a86a9491a44c6801693b
root=$(mktemp -d /tmp/g02-joint.XXXXXXXX)
root=$(cd "$root" && pwd -P)
echo "$root"
mkdir "$root"/{rules_rust-main,assembled,logs,temp}
git -C ../.. archive "$parent" | tar xf - -C "$root/rules_rust-main"
# B includes the runner startup change. A and B register adjacent wrapper options.
git -C ../.. archive "$b" | tar xf - -C "$root/assembled"
git show "$a:g02/a/input-bytes.patch" | git -C "$root/assembled" apply -C1
git -C ../.. diff "$parent" "$c" -- rust/private > "$root/c.patch"
git -C "$root/assembled" apply "$root/c.patch"

cp -R fixture "$root/workspace"
cd "$root/workspace"
for f in MODULE BUILD; do cp "$f.bazel.in" "$f.bazel"; done
export USE_BAZEL_VERSION=${USE_BAZEL_VERSION:-9.3.1} TMPDIR="$root/temp" SOURCE_DATE_EPOCH=1700000000
opt='--modify_execution_info=^(Rustc|RustcMetadata|RustStampEnv|CargoBuildScriptRun)$=+supports-path-mapping'

run() {
  local name=$1 base=$2 cache=$3 mode=$4 suffix=$5 variant=$6 expected=$7
  local record="$root/logs/$name"
  shift 7
  local startup=(--ignore_all_rc_files --max_idle_secs=120 --output_base="$root/ob-$base")
  local flags=(--jobs=3 --experimental_output_paths="$mode" --platform_suffix="$suffix"
    --spawn_strategy=sandboxed --disk_cache="$root/cache-$cache"
    --override_module="rules_rust=$root/$variant" --workspace_status_command="echo STABLE_JOINT 41"
    --@rules_rust//rust/settings:pipelined_compilation --noshow_progress "$@")
  if ! bazel "${startup[@]}" build "${flags[@]}" --execution_log_json_file="$record.json" //:app > "$record.log" 2>&1; then
    tail -18 "$record.log"
    return 1
  fi
  [[ "$root/ob-$base/external/rules_rust+" -ef "$root/$variant" ]] || exit 2
  ./bazel-bin/app > "$record.stdout"
  echo "$name $(cat "$record.stdout")"
  grep -Fxq "$expected" "$record.stdout"
  if [[ "$name" == Host ]]; then
    bazel "${startup[@]}" aquery "${flags[@]}" 'mnemonic("^Rustc$", //:app)' > "$record.aquery"
    grep 'Inputs: ' "$record.aquery" | grep -q 'host.txt'
  fi
}

initial='cedar read-cedar 73 41'
run Parent parent parent off W rules_rust-main "$initial"
if run Forced forced forced strip E rules_rust-main "$initial" "$opt"; then
  echo 'Expected the unmodified runner startup to fail' >&2
  exit 1
fi
grep -Fq 'Error running rustc to get target information: No such file or directory' "$root/logs/Forced.log"
[[ "$root/ob-forced/external/rules_rust+" -ef "$root/rules_rust-main" ]]
run Off off off off O assembled "$initial"
run ColdA a shared strip A assembled "$initial" "$opt"
run WarmB b shared strip B assembled "$initial" "$opt"
run ColdB cold cold strip B assembled "$initial" "$opt"
printf 'maple\n' > word.txt
run Edit b shared strip B assembled 'maple read-maple 73 41' "$opt"
printf '89\n' > host.txt
run Host b shared strip B assembled 'maple read-maple 89 41' "$opt"

cd "$root/logs"
jq -en --slurpfile a ColdA.json --slurpfile b WarmB.json --slurpfile cold ColdB.json \
  --slurpfile edit Edit.json --slurpfile host Host.json -f "$probe/check.jq"
