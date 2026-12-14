#!/usr/bin/env bash
# Instrument the existing generated-toolchain unit fixture in a disposable export.
set -euo pipefail
root=${1:?G0 prepare.sh directory}
repo=${2:?fresh git archive of rules_rust}
name=${3:?log prefix}
mode=${4:?off or strip}
toolchain=test/unit/cc_toolchain_path_mapping
fixture="$repo/$toolchain/cc_toolchain_path_mapping_test.bzl"
[[ ! -e "$repo/.git" && "$repo" == "$root/"* ]]
if ! grep -q 'g02_target' "$fixture"; then
    awk -v probe="g02/c/link_probe.sh" '
      /ctx.actions.write\(linker, "",/ {
        print "    decoy = ctx.actions.declare_file(ctx.label.name + \"/decoy/linker\")"
        print "    ctx.actions.write(decoy, \"#!/bin/sh\\necho EXECUTABLE=decoy >&2\\nexit 18\\n\", is_executable = True)"
        print "    ctx.actions.write(linker, \"\"\"\\"
        while ((getline line < probe) > 0) print line
        print "\"\"\", is_executable = True)"
        next
      }
      /DefaultInfo\(files = depset/ {sub(/linker, script/, "decoy, linker, script")}
      /native.toolchain\(/ {
        print "    native.config_setting(name = \"g02_target\", values = {\"compilation_mode\": \"fastbuild\"})"
        print
        print "        target_settings = [\":g02_target\"],"
        next
      }
      {print}
    ' "$fixture" > "$fixture.tmp"
    cp "$fixture.tmp" "$fixture"
    rustc="$repo/rust/private/rustc.bzl"
    awk '
      /^            if linker_file:$/ {
        print "            if ctx.label.package == \"test/unit/cc_toolchain_path_mapping\":"
        print "                path = _get_linker_path(linker_config)"
        print "                candidates = _linker_files(cc_toolchain).to_list()"
        print "                decoys = [f for f in candidates if f.path.endswith(\"/decoy/linker\")]"
        print "                if not linker_file or len(decoys) != 1 or linker_file.path != path:"
        print "                    fail(\"missing expected linker or basename decoy\")"
        print "                if _exact_linker_file(path, decoys) != None or _exact_linker_file(path, candidates + [linker_file]) != None:"
        print "                    fail(\"accepted an absent or duplicate match\")"
        print "                print(\"G02 selector checked\", len(candidates))"
      }
      {print}
    ' "$rustc" > "$rustc.tmp"
    cp "$rustc.tmp" "$rustc"
fi
cd "$root"
if bash build.sh "$name" a feat "$name" "$mode" --jobs=3 \
    '--modify_execution_info=^(Rustc|RustcMetadata)$=+supports-path-mapping' \
    --override_module="rules_rust=$repo" "--extra_toolchains=@rules_rust//$toolchain:cc_toolchain" \
    --@rules_rust//rust/settings:toolchain_linker_preference=cc "@rules_rust//$toolchain:binary"; then
    echo "expected diagnostic linker to stop" >&2
    exit 1
fi
[[ "$root/ob-a/external/rules_rust+" -ef "$repo" ]]
grep 'G02 selector checked' "logs/$name.log"
grep 'EXECUTABLE=exact' "logs/$name.log"
expect=ok
if [[ "$mode" == strip ]]; then expect=missing; fi
for channel in FLAG ARGENV ENV; do
    grep -E "[[:space:]]$channel=$expect$" "logs/$name.log"
done
