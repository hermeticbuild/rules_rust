#!/usr/bin/env bash
# On disposable direct smoke fixtures only.
set -euo pipefail
root=${1:?G0 prepare.sh directory}
repo=${2:?rules_rust repository to test}
name=${3:?log prefix and suffix}
mode=${4:?off or strip}
here=$(cd "$(dirname "$0")" && pwd -P)
if ! test -d "$root/direct/location"; then
    cp -R "$here/location" "$root/direct/"
    cp "$root/direct/location/BUILD.bazel.in" "$root/direct/location/BUILD.bazel"
fi
cd "$root"
bash build.sh "$name" "${BASE:-a}" location "$name" "$mode" --jobs=3 \
    '--modify_execution_info=^(Rustc|RustcMetadata)$=+supports-path-mapping' \
    "--override_module=rules_rust=$repo" --materialize_param_files \
    //location:contract //:located //audit:flag
[[ "$root/ob-${BASE:-a}/external/rules_rust+" -ef "$repo" ]]
direct/bazel-bin/audit/flag | grep -Fx 'read settings'
direct/bazel-bin/location/reader | grep -Fx 'read settings, blue, override and literal'
jq -se --arg mode "$mode" '
    [.[] | select(.targetLabel=="//location:reader" and .mnemonic=="Rustc")] |
    length == 1 and
    (.[0].commandArgs | any(startswith("@${pwd}/bazel-out/cfg/") and endswith("/settings.args"))) == ($mode=="strip")
' "logs/$name.json" >/dev/null
