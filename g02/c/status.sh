#!/usr/bin/env bash
# On a disposable direct smoke fixture. Changes the fixture sources.
set -euo pipefail
root=${1:?G0 prepare.sh directory}
repo=${2:?rules_rust repository to test}
name=${3:?log prefix and suffix}
mode=${4:?off or strip}
shift 4
opts=(--jobs=3 "$@")
cd "$root"
sed 's/{STABLE_AUDIT}/{STABLE_AUDIT} {AUDIT}/' direct/audit/BUILD.bazel.in > direct/audit/BUILD.bazel
printf '%s\n' 'fn main() { println!("{}", env!("VALUE")); }' > direct/audit/stamped.rs
run() {
  local record=$name$1
  bash build.sh "$record" a "$name" "$name" "$mode" \
    "--override_module=rules_rust=$repo" \
    "--workspace_status_command=echo STABLE_AUDIT $2 && echo STABLE_UNUSED $3 && echo AUDIT $4" \
    '--modify_execution_info=^(Rustc|RustcMetadata|RustStampEnv)$=+supports-path-mapping' \
    "${opts[@]}" //audit:stamped
  [[ "$root/ob-a/external/rules_rust+" -ef "$repo" ]]
  direct/bazel-bin/audit/stamped | tee "logs/$record.stdout"
  jq -r 'select(.targetLabel=="//audit:stamped") | [.mnemonic, .runner, .digest.hash[0:10]] | @tsv' "logs/$record.json"
}
run First 41 zero 53
run Used 43 zero 53
run Ignored 43 one 53
run Volatile 43 one 55
echo '// source edit' >> direct/audit/stamped.rs
run Source 43 one 55
for step in First Used Ignored Volatile Source; do
  expect="43 53"
  case "$step" in
    First) expect="41 53";;
    Source) expect="43 55";;
  esac
  grep -Fxq "$expect" "logs/$name$step.stdout"
  jq -se --arg step "$step" '
      [.[] | select(.targetLabel=="//audit:stamped") | .mnemonic] | sort ==
      (if $step=="First" or $step=="Used" then ["RustStampEnv","Rustc"]
       elif $step=="Ignored" then ["RustStampEnv"]
       elif $step=="Source" then ["Rustc"]
       else [] end)' "logs/$name$step.json" >/dev/null
done
