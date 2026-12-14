# G0.3 C · Workspace status and incremental stamping

**Require the behavior of [Bazel #33156](https://github.com/bazelbuild/bazel/pull/33156) only for mapping actions that directly consume workspace status.** Keep stable and volatile status as normal inputs. An unfixed Bazel must still build stamped targets with global strip and with mapping off. Keep the opt-in off for those direct readers on unfixed versions. A minimum release for the feature remains unverified. No reason surfaced here to raise the general Bazel requirement or to introduce a runfiles workaround.

## Why this fails

The paths already have the right spelling. In [the Rust rule](https://github.com/hermeticbuild/rules_rust/blob/2ea8d0ade7437669b56f41d407a8598669447ffe/rust/private/rustc.bzl#L2436-L2474), RustStampEnv takes `ctx.info_file`. Rustc and the metadata compile take `ctx.version_file`. Each action sees one file directly under `bazel-out`. An unfixed mapper can replace its filename with `cfg`, where a directory is also needed. With both files in one action, the two names collide and the action falls back. A two-file test alone hides the one-file failure.

## Results

Darwin arm64. Unmodified Rust revision `2ea8d0ade7437669b56f41d407a8598669447ffe` except the additional scope control. Diagnostic execution requirements only. The test binary asserts the stamped rlib agrees with its own value. The plain rlib and its metadata control unrelated rebuilds. The additional StatusPair action checks that both status files are nonempty and reports the paths and roots from an Args callback.

| Bazel | Unmodified server, forced strip for one mnemonic at a time | Local server under strip |
| --- | --- | --- |
| 8.7.0 | All three fail staging | Pass with [adaptation](older.patch) |
| 9.3.1 | All three fail staging | Pass with same adaptation |
| 10.0.0rc4 | All three fail staging | Pass with the [exact mapper diff](https://github.com/bazelbuild/bazel/commit/248ac8a97911fea97fb6c066fe355dfed77ca2e0) |

Each of the nine expected failures names the stamped library and `bazel-out/cfg (File exists)`. The fixed runs leave `bazel-out/stable-status.txt`, `bazel-out/volatile-status.txt` and their root unchanged. Normal output arguments use `bazel-out/cfg/…` while the execution log records configured artifact destinations. The pair maps on the fixed servers. It falls back on stock under strip.

| Step | Executed Rust actions in this fixture | Binary |
| --- | --- | --- |
| Cold | Both resolvers, both stamped full compiles, stamped library metadata, plain full and metadata | `41 53` |
| Used stable value changes | Both resolvers and three stamped compiles | `43 53` |
| Unused stable key changes | Both resolvers only | `43 53` |
| Volatile value changes | None | `43 53` |
| Both stamped sources change | Three stamped compiles only | `43 55` |

StatusPair also runs on the first three steps. This trace holds for all three versions on stock and local servers with separate off and strip bases and private caches. Stock strip keeps the parent rules' Rust opt-ins disabled for the successful sequence. Fixed strip forces all three Rust mnemonics. The extra [scope control](scope.patch) on stock 9.3.1 uses an isolated rules export to opt in unstamped compiles only. Plain Rustc and RustcMetadata map alongside normal stamped builds in the same graph. This is a feasibility test, with no version detection. On 8.7.0 both servers also produced `43 55` under off with standalone execution and runfiles links disabled, with four local actions for the stamped targets.

## Reproduce

Use macOS arm64, Bazelisk as `bazel`, a JDK 25 in `JAVA_HOME`, jq and two Git checkouts containing the revisions in [prepare.sh](prepare.sh). The Bazel checkout needs the three release trees and the PR commit with its parent. Fetch the PR ref if it is missing. Run from the rules_rust checkout, setting `bazelsrc` to an absolute path. Set `probe` to the directory containing this report if using a separate copy.

```bash
set -euo pipefail
probe="$PWD/g03/c"
root=$(mktemp -d /tmp/pm-stamp.XXXXXXXX)
for v in 9.3.1 8.7.0 10.0.0rc4; do
    r="$root/$v"
    mkdir "$r"
    bash "$probe/prepare.sh" "$r" "$PWD" "$bazelsrc" "$v"
    for server in stock fixed; do bash "$probe/run.sh" "$r" "$server"; done
    if [[ $v == 9.3.1 ]]; then bash "$probe/run.sh" "$r" scope; fi
    bash "$probe/verify.sh" "$r" > "$r/results.tsv"
done
```

[Preparation](prepare.sh) compiles the changed Java source into a private copy of the official server JAR. [The launcher](java.sh) keeps the embedded runtime. No shared Bazel installation is modified. The older mapper lacks the later archived-tree code, so its patch implements the relevant checks against its own source. [Execution](run.sh) records class loading, action logs, program output and the status pair. [Verification](verify.sh) checks the selected JAR, values, evidence of failures, and [the exact action set, paths, runner and output digests](verify.jq). Expect 100 action rows for 9.3.1 and 80 each for the others. Empty volatile steps are asserted directly.

**Limits.** The 10.0.0rc4 stamping matrix isolates a separate generated Apple linker problem with the legacy macOS toolchain selection. SDK warnings on this host did not prevent successful links. This probe exercises ordinary stamp values and working rlib metadata. It leaves path-bearing environment values, precedence, real release detection, remote execution, other platforms and final integrated C31 coverage open. These are local builds of Bazel for testing. No shipping release or product activation is claimed.
