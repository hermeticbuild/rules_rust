# G0.2 C · Bazel and toolchain constraints

14 December 2026. macOS arm64, Bazel 9.3.1 Darwin sandbox except where indicated. Rust parent `2ea8d0ade7437669b56f41d407a8598669447ffe`, downstream `1e9079dab900461a5a6933c8c2794e834b1fdaa7`. All results use diagnostic eligibility. No candidate checks close here.

The experiments are cumulative commits on this branch. `1ab213da7` stages workspace status, `1c4aac601` adds linker selection, `8cfc32fd1` adds singular locations. `db1c40769` restores the parent rules and tests. The review tip contains only the experiments' replay files and findings.

## G3 · Status inputs

**Reject two symlinks.** With direct status inputs, forcing just RustStampEnv or just Rustc fails before launch at `bazel-out/cfg (File exists)`. Symlinking both fixes staging but loses incremental behavior. The resolved JSON digest stayed `05ccb2e4cd…` while the staged volatile digest changed from `24930af302…` to `de01f6632d…` to `73e58567c0…`. Even unused stable and volatile-only edits ran the compiler. An ordinary output does not retain the [constant metadata of version_file](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/actions/ActionCacheChecker.java#L594-L611).

**A working alternative in the sandbox.** A stable symlink feeds the resolver. A private executable target used only for its runfiles carries the original volatile artifact to the compile. Its path comes from a File in Args. Bazel [preserves constant metadata inside runfiles](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/actions/RunfilesArtifactValue.java#L96-L106). The private implicit dependency is shared per execution configuration. Stamped targets add a symlink action and use a runfiles tree. No public provider change. A caller of the internal helper without the new attribute continues to use the direct volatile input and would need to remain unmapped.

| Only change since previous build | Resolver | Rustc | Program |
| --- | --- | --- | --- |
| Initial | Ran | Ran | 41 53 |
| Consumed stable key | Ran | Ran | 43 53 |
| Unused stable key | Ran | Skipped | 43 53 |
| Volatile key | Skipped | Skipped | 43 53 |
| Source | Skipped | Ran | 43 55 |

The parent off, the 9.3.1 prototype off and mapped, and the 8.7.0 mapped prototype all produced that sequence. Mapped runs also passed with `--nobuild_runfile_links`. All 25 stamp tests passed against `1ab213da7` with revised action assertions.

**One fixed-mode regression blocks adoption.** Standalone off passed with runfiles on 9.3.1. On 8.7.0, standalone off with `--enable_runfiles=no --nobuild_runfile_links` passed on the parent. The prototype failed opening the missing runfiles tree. The diagnostic [plain manifest lookup](manifest.patch) restored all five observations. This only tests an unescaped Darwin entry. Before accepting this direction, weigh a supported runfiles lookup against upstream handling of top-level status inputs. Do not rely on [the restricted configuration method](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/analysis/config/BuildConfigurationValue.java#L888-L892). Remote materialization, manifest escaping or disabled manifests, Windows, metadata reads and per-configuration overhead remain open.

## G3 · Authored locations

Parent strip staged both files under `cfg`. The wrapper tried to write `settings.args.expanded` under the original configuration and rustc failed to open `asset.dat`. The prototype binds one exact declared expansion using the existing expansion result and its File. Rust flags use Args. For env values a multiline parameter file produced by the consuming spawn is passed as the first `--env-file`. This preserves file overrides. The existing CrateInfo env dictionary passed the unchanged reader assertion.

The [fixture](location/BUILD.bazel.in) consumed the intended bytes next to a same-basename decoy, used the supplied cfg, checked a percent suffix, preserved `${input_0} manual/bazel-out/example`, and observed the user-file override. A runtime assertion retaining the sandbox path failed the existing output guard. Keeping that comparison at compile time passed in both modes. Materialized records showed `ASSET=${pwd}/bazel-out/cfg/bin/location/selected/asset.dat`. Across fresh output bases LocA and LocB, the reader hit the disk cache with execution digest `f3da25ef00f3…` and output `c667568085dc…`. The response-only binary hit too. The generated library `//:located` still missed with changing `-Cmetadata`, a Track A issue.

**Limit the claim to one singular expansion.** The helper does repeated file scans. Resolve declared identity once before broadening it. Multiple and plural directives, make variables, opaque generated files, general escaping, product-specific wrappers and interactions with stamps still need separate evidence. The probe leaves eligibility unchanged.

## G7 · Executable, feature arguments and environment

On the downstream Apple binary, the stock getter yielded `bazel-out/darwin_arm64-opt-exec/…/cc_wrapper.sh`, absent in the mapped sandbox. Matching the exact path to the existing linker file set and passing the File changed only `--codegen=linker`. Inputs and environment matched. The mapped execution printed `confirmed manifest_path_probe`. The new `--prepend-path` value named the external LLVM directory containing the staged dsymutil input. This probe does not establish packed debug output. The direct workspace also emitted an SDKSettings.plist linker warning.

**Use exact matches only.** A real second tool named `linker` was present. The requested one ran. The helper also declined a decoy-only subset and an injected duplicate candidate. The latter exercises selector logic with a synthetic list. Actual depset ambiguity remains unproven. Preserve the existing getter for source/absolute paths and the string API of `get_linker_and_args` used by Cargo and bindgen. A missing or ambiguous generated match remains unsafe to opt in. Flattening the linker file set per link needs cost review. Five entries were observed in the synthetic toolchain.

**A separate stock 9.3.1 limitation remains.** The [diagnostic linker](link_probe.sh) reads a generated linker script through each feature channel, then intentionally exits 17. All three reads succeeded off. Under strip the exact linker still ran, but `-Wl,-T,…`, the derived `-LIBPATH:…` and the `LIB` environment entry all retained the configured path. All three reads failed although the linker script was staged under `cfg`. [CcModule](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/rules/cpp/CcModule.java#L109-L131) and [CcToolchainFeatures](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/rules/cpp/CcToolchainFeatures.java#L905-L916) use a no-op mapper here. Deferring the getter into map_each alone is insufficient. Prefer an upstream fix or a narrowly justified fallback for these affected feature strings. Retest the three real opens on any proposed Bazel fix.

With `experimental_use_cc_common_link` the real direct app printed 42. The app and shared library both used mapped Rustc then separate CppLink actions with configured object inputs and parameter files. This demonstrates that handoff only. The Rustc executable fix cannot establish native link mapping.

## Reproduce

Run from the branch tip with the local G0 planning bundle and a clone of the downstream fork. Set `G0_PROBES` to the absolute path of `plans/path-mapping/probes`, and `RULES_RS` to the downstream checkout. The paths below are disposable exports. The fixture scripts print or inspect observed results. Use the build logs for the two intended failures.

```bash
set -eu
export USE_BAZEL_VERSION=9.3.1
p=${G0_PROBES:?}
d=$(bash "$p/prepare.sh" 2ea8d0ade)
d=$(cd "$d" && pwd -P)
bash "$p/prepare-downstream.sh" "$d" "${RULES_RS:?}" 1e9079da
for v in 1ab213da7 1c4aac601 8cfc32fd1; do
    mkdir "$d/$v"
    git archive "$v" | tar xf - -C "$d/$v"
done
bash g02/c/status.sh "$d" "$d/rules_rust-main" Original off
for action in RustStampEnv Rustc; do
    if bash "$d/build.sh" "Parent$action" a base Parent strip --jobs=3 \
        "--modify_execution_info=^$action"'$=+supports-path-mapping' \
        '--workspace_status_command=echo STABLE_AUDIT 41' //audit:flag //audit:stamped //:located; then
        exit 1
    fi
    grep 'bazel-out/cfg (File exists)' "$d/logs/Parent$action.log"
done
bash g02/c/symlinks.sh "$d"
bash g02/c/status.sh "$d" "$d/1ab213da7" Mapping strip --nobuild_runfile_links
bash g02/c/status.sh "$d" "$d/1ab213da7" Unmapped off
(
    cd "$d/direct"
    bazel --ignore_all_rc_files --output_base="$d/ob-a" --max_idle_secs=180 test --jobs=3 \
      --override_module="rules_rust=$d/1ab213da7" --spawn_strategy=sandboxed --disk_cache="$d/cache-unit" \
      @rules_rust//test/unit/stamp:stamp_test_suite
)
bash g02/c/location.sh "$d" "$d/8cfc32fd1" LocA strip
BASE=b bash g02/c/location.sh "$d" "$d/8cfc32fd1" LocB strip
BASE=o bash g02/c/location.sh "$d" "$d/8cfc32fd1" LocOff off
bash g02/c/linker.sh "$d"
bash g02/c/feature.sh "$d" "$d/1c4aac601" FinalFeatureOff off
bash g02/c/feature.sh "$d" "$d/1c4aac601" FinalFeature strip
bash "$d/build.sh" NativeStrip a native NativeStrip strip --jobs=3 \
    '--modify_execution_info=^(Rustc|RustcMetadata)$=+supports-path-mapping' \
    "--override_module=rules_rust=$d/8cfc32fd1" \
    --@rules_rust//rust/settings:experimental_use_cc_common_link //:app //:shared
"$d/direct/bazel-bin/app"
```

For the 8.7.0 manifest boundary, use its own export. The direct repository override must select the prototype. Bazel 8.7.0 kept the original local override with the short repository name in `--override_repository`. The replay now uses `--override_module` and verifies the resolved symlink.

```bash
export USE_BAZEL_VERSION=8.7.0
e=$(bash "$p/prepare.sh" 2ea8d0ade)
e=$(cd "$e" && pwd -P)
bash g02/c/status.sh "$e" "$d/8cfc32fd1" E8Rule strip --nobuild_runfile_links
options=(off --nobuild_runfile_links --enable_runfiles=no --spawn_strategy=standalone)
bash g02/c/status.sh "$e" "$e/rules_rust-main" ParentManifest "${options[@]}"
if bash g02/c/status.sh "$e" "$d/8cfc32fd1" ManifestOnly "${options[@]}"; then exit 1; fi
grep 'No such file or directory' "$e/logs/ManifestOnlyFirst.log"
mkdir "$e/manifest"
git archive 8cfc32fd1 | tar xf - -C "$e/manifest"
(cd "$e/manifest" && patch -p1) < g02/c/manifest.patch
bash g02/c/status.sh "$e" "$e/manifest" ViaManifest "${options[@]}"
```

The original 9.3.1 runs used the equivalent repository override. The replay helpers consolidate those invocations and require fresh exports. Full shell syntax and isolated probe results have been checked. The combined replay above has not been run as one sequence.
