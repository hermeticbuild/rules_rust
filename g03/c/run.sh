#!/usr/bin/env bash
# Run in a fresh directory made by prepare.sh. Keep each client and cache isolated.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "${1:?prepared directory}" && pwd -P)
server=${2:?stock, fixed or scope}
export USE_BAZEL_VERSION=$(cat "$root/version")
cd "$root/direct"
log=$root/logs/$server
mkdir "$log"
startup=(--ignore_all_rc_files --max_idle_secs=45
    "--host_jvm_args=-Xlog:class+load=info:file=$log/classes-%p")
case "$server" in
    fixed) startup+=(--server_javabase="$root/fixed") ;;
    stock|scope) ;;
    *) exit 2 ;;
esac
common=(--jobs=2 --spawn_strategy=sandboxed --noshow_progress --keep_going
    --@rules_rust//rust/settings:pipelined_compilation --output_groups=default,build_metadata)
if [[ $USE_BAZEL_VERSION == 10.0.0rc4 ]]; then
    # Isolate stamping from the separate generated Apple linker issue.
    common+=(--repo_env=BAZEL_USE_LEGACY_MACOS_TOOLCHAIN=1 --repo_env=BAZEL_NO_APPLE_CPP_TOOLCHAIN=1)
fi

build() {
    local id=$1 mode=$2 pattern=$3
    shift 3
    bazel "${startup[@]}" --output_base="$root/ob-$server-$mode" build "${common[@]}" --disk_cache="$root/cache-$server-$mode" \
        --experimental_output_paths="$mode" --platform_suffix=Status \
        --execution_log_json_file="$log/$id.json" \
        "--workspace_status_command=echo STABLE_AUDIT $used && echo STABLE_UNUSED $unused && echo AUDIT $volatile" \
        "--modify_execution_info=^${pattern}\$=+supports-path-mapping" \
        "$@" > "$log/$id.log" 2>&1
}

sequence() {
    local mode=$1 pattern=$2 step id expected
    cp "$probe"/fixture/*.rs audit/
    used=41 unused=zero volatile=53
    for step in First Used Ignored Volatile Source; do
        case "$step" in
            Used) used=43 ;;
            Ignored) unused=one ;;
            Volatile) volatile=55 ;;
            Source) echo '// source edit' >> audit/stamped.rs
                    echo '// source edit' >> audit/stamped_lib.rs ;;
        esac
        id=$mode$step
        build "$id" "$mode" "$pattern" //audit:stamped //audit:stamped_lib //audit:plain //audit:both || {
            tail -22 "$log/$id.log"; exit 1
        }
        expected="43 53"
        if [[ $step == First ]]; then expected="41 53"; fi
        if [[ $step == Source ]]; then expected="43 55"; fi
        bazel-bin/audit/stamped > "$log/$id.stdout"
        grep -Fxq "$expected" "$log/$id.stdout"
        cp bazel-bin/audit/both.txt "$log/$id.pair"
        echo "$id $(cat "$log/$id.stdout")"
        jq -r 'select(.targetLabel | startswith("//audit:")) |
            [.targetLabel,.mnemonic,.runner,.actualOutputs[0].path] | @tsv' "$log/$id.json"
    done
}
all='(Rustc|RustcMetadata|RustStampEnv)'
if [[ $server == scope ]]; then
    # Extra unfixed-server control. Only edit a separate copy of the archived rules.
    [[ $USE_BAZEL_VERSION == 9.3.1 ]]
    cp -R "$root/rules_rust" "$root/scoped"
    (cd "$root/scoped" && git apply "$probe/scope.patch")
    common+=("--override_module=rules_rust=$root/scoped")
    sequence strip None
    exit 0
fi
sequence off "$all"
if [[ $USE_BAZEL_VERSION == 8.7.0 ]]; then
    saved=("${common[@]}")
    common+=(--nobuild_runfile_links --enable_runfiles=no --spawn_strategy=standalone)
    build noLinks off None //audit:stamped || { tail -20 "$log/noLinks.log"; exit 1; }
    bazel-bin/audit/stamped | grep -Fx '43 55'
    common=("${saved[@]}")
fi
if [[ $server == stock ]]; then
    sequence strip None
    for mn in RustStampEnv Rustc RustcMetadata; do
        if build "broken$mn" strip "$mn" //audit:stamped_lib; then
            echo "Expected staging failure in $mn" >&2
            exit 1
        fi
        grep 'bazel-out/cfg (File exists)' "$log/broken$mn.log" | grep -F '//audit:stamped_lib'
    done
else
    sequence strip "$all"
fi
grep 'StrippingPathMapper source:' "$log"/classes-* | head -1
