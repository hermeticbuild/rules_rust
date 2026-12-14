#!/usr/bin/env bash
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "${1:?prepared directory}" && pwd -P)
v=$(cat "$root/version")
servers=(stock fixed)
if [[ $v == 9.3.1 ]]; then servers+=(scope); fi
for server in "${servers[@]}"; do
    cd "$root/logs/$server"
    jar=A-server.jar
    if [[ $server == fixed ]]; then jar=fixed.jar; fi
    if [[ $v == 8.7.0 ]]; then
        jq -se '[.[] | select(.targetLabel | startswith("//audit:")) | [.runner,.mnemonic]] | sort ==
            [["local","RustStampEnv"],["local","RustStampEnv"],["local","Rustc"],["local","Rustc"]]' noLinks.json >/dev/null
    fi
    grep -h 'StrippingPathMapper source:' classes-* | grep -F "/$jar" >/dev/null
    for mode in off strip; do
        if [[ $server == scope && $mode == off ]]; then continue; fi
        for step in First Used Ignored Volatile Source; do
            id=$mode$step
            jq -sr --arg v "$v" --arg server "$server" --arg mode "$mode" --arg step "$step" \
                -f "$probe/verify.jq" "$id.json"
            expected='43 53'
            if [[ $step == First ]]; then expected='41 53'; fi
            if [[ $step == Source ]]; then expected='43 55'; fi
            grep -Fxq "$expected" "$id.stdout"
            tail -4 "$id.pair" | diff -u <(printf '%s\n' bazel-out/stable-status.txt bazel-out/volatile-status.txt bazel-out bazel-out) - >&2
        done
    done
done
for mn in RustStampEnv Rustc RustcMetadata; do
    grep -F 'bazel-out/cfg (File exists)' "$root/logs/stock/broken$mn.log" | grep -F '//audit:stamped_lib' >/dev/null
done
