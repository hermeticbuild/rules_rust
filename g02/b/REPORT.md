# G0.2 B · Cargo records and their readers

**Finding.** Existing `BuildInfo` and `DepInfo` identify the writer's directory for the ordinary Cargo handoff. They cannot establish who encoded an arbitrary file. A later script can also re-export somebody else's path. The current proposals fail those cases even with the global mode unchanged. Keep both designs experimental. The tip has the original rules plus these probes.

## Reproduce

On macOS arm64 with Bazelisk as `bazel`, Bash, jq and Git, use a clone retaining the experiment commits. The downstream checkout must have the pinned Git object available. Run from the repository root.

```bash
bash g02/b/replay.sh
bash g02/b/downstream.sh /path/to/hermeticbuild/rules_rs
```

Each script prints a new temporary directory. Review `logs/*.json`, `logs/*.log` and the generated files. The first script expects both successful builds and specific failures. All runs used Bazel 9.3.1, Darwin sandbox, isolated disk caches, no user rc, no remote execution. The direct workspace uses the repository defaults. The downstream extension registers Rust 1.96.1. Some successful links warned about a missing `SDKSettings.plist`.

| Revision | Purpose |
| --- | --- |
| `2ea8d0ade7437669b56f41d407a8598669447ffe` | Rust baseline, also the default pin of `rules_rs` at `1e9079dab900461a5a6933c8c2794e834b1fdaa7` |
| `04d8a2f219a1e6f4002e0cbfecccd1216901c253` | Route selected runner defaults through file-valued arguments |
| `54a1c746266964dfe2416530d34e46b4b8ea1395` | Resolve each record against its original producer's `OUT_DIR` |
| `0073c449d9cb786c11f1c93fa58dc4b3739c2a66` | Narrow follow-up using a private marker and preserving a standalone literal token |

## What worked

- **Startup, P08.** On the baseline a forced mapped `CargoBuildScriptRun` tried to query rustc at the original configured path and failed with ENOENT. `04d8a2f21` supplied the Rust compiler, manifest directory, encoded sysroot and optional tools through typed arguments after the normal overrides. It kept the query flags separate. A mapped writer ran, yet its link search file still contained `${pwd}/${bazel-out/cfg/...}`. The unmodified G0 native chain's unmapped compiler could not find `probe`. Startup and record resolution are independent obligations.
- **File ownership, P05–P07.** In `54a1c7462`, the Cargo runner uses the existing symbolic own-directory convention for flags and metadata. Rustc receives only the selected flag files paired with their producing directory from `DepInfo.transitive_build_infos`. The wrapper resolves them before flattening, including files with transitive search paths. For `DEP_*`, compare the exact `dep_env` File with the corresponding BuildInfo entry and pass the associated directory as a typed input to the next runner. No public field changed. The per-file idea derives from `bazelbuild/rules_rust` commit `72fff7d1c959ab10edd96f3dde3f0db607f00474`. A global short-path key cannot distinguish the two configured copies below.
- **Layouts.** The direct replay changes the writer's mnemonic to `G02Writer` in a temporary export solely to select its eligibility independently of the second script. With `strip` fixed, the writer and reader independently ran mapped or unmapped in all four pairings. The consumer Rustc actions followed the second script. All four programs printed `17 53`. The [reader](native/reader.rs) checked both Cargo metadata spellings, one and two trailing backslashes plus a sentinel, supplied continuation, manifest data from its cwd, a real rustc invocation and the writer's header against a wrong same-name file. The [carrier](native/carrier.rs) opened the header via `rustc-env`. The [app](native/app.rs) checked the literal `${input_0}=manual/bazel-out/example`, called the native archive and verified a second symbol from an unscoped link argument naming a real generated object. The compile flag file contained the expected `-L` but the independent necessity of that search entry was not tested.
- **Cache and edits.** A cache primed only through the writer under suffix P yielded a writer disk hit in a fresh output base under suffix Q. The reader and app executed. Editing only the C header and then only the symbol body produced `17 53 → 19 53 → 19 59`. Reverting restored `17 53` from disk. Across all four layout pairs, the writer's env, compile flags, link search and metadata bytes shared respective digest prefixes `e92de27`, `df7a4ed`, `6e55cae`, `daadcd5` in the initial runs.
- **Collision.** Two configured copies of [one writer](double/BUILD.bazel.in) produced different bytes at the same short path. In the first design both writers mapped. Both readers fell back naturally and read `one two` in either dependency order. The logged command paired each dep-env file with its own configured directory. The private-marker follow-up regressed this test.
- **Downstream, C35.** `from_cargo`, the real public Rust binary wrapper and a local repository override were exercised. The script checks the resolved override. Only the manifest library was opted in, leaving the generated Apple linker out of the comparison. With suffixes A and B in distinct output bases, main executed twice with digests `1a16e589fa63` and `57c292dc1d78`. Its command included two unused configured substitution keys. Removing the keys with the per-file prototype yielded `033a60c21cb0` twice, with a disk hit in B. All four library outputs hashed to `49a48fad588a…`. All four binaries confirmed the manifest. No downstream rule edit was needed.

## Counterexamples to preserve

| Case | Observed outcome | Consequence |
| --- | --- | --- |
| [Literal metadata](edge/writer.rs) | With mapping off, main preserved literal `${out_dir}`. The first design silently replaced it with a directory. | Binding the exact owner does not identify which characters were meant as a path. |
| [External producer](edge/provided.bzl) | An untouched public `BuildInfo` producer supplied a file with a valid continuation and an output directory. With mapping off, main read `foo` and `bar` joined by a newline. The first design assumed generated syntax and failed with `Wrong environment file format`. `cargo_dep_env` with no directory still passed. | Distinguish a writer's format from file ownership. A matching File alone does not prove generated syntax. |
| [External provider relay](double/variants.bzl) | The private origin experiment fixed the preceding two examples in both modes. It matched only `${pwd}/${out_dir}` and used generated parsing only for a marked origin. But an unchanged rule forwarding DefaultInfo, CrateInfo and DepInfo lost the marker. It passed on main with mapping off. With the marker design both orders failed in off and strip. | Private data is insufficient when the data has to survive pre-existing public-provider relays. The narrower token match also leaves a literal full sequence unresolved as a design problem. |
| [Forwarded file](edge/reader.rs) | A mapped writer exported a header. An unmapped second script opened it successfully, then emitted its physical path via `rustc-env`. Rustc staged `bazel-out/cfg/bin/edge/writer.out_dir/value.h` but attempted `darwin_arm64-fastbuild-F/bin/edge/writer.out_dir/value.h` and failed. All-off worked. | Binding a file to its own writer cannot identify another writer's path inside the file. The input was present. A third consumer must resolve the original reference as well. |

## Other controls and limits

Using the same direct module, `bazel test` off on main passed `@rules_rust//cargo/private/cargo_build_script_runner:test`, `:bin_test` and `@rules_rust//util/process_wrapper:process_wrapper_test`. On `54a1c7462` the latter two passed. The library suite passed 19 of 20 tests. `scoped_link_args_preserve_names_order_and_paths` expected the old `${out}` key. Changing only that expected test string to `${out_dir}` in a disposable export recovered all three targets. Keep the real scoped-link effects as separate acceptance checks.

Retain the per-file binding experiments and the typed startup paths. Keep generated record interpretation and forwarded references open. An explicit format marker in generated bytes could survive a relay but could break existing external readers. Establish that compatibility boundary before selecting any wire change. Another question is how a forwarded reference carries the original producer identity without global matching or guessing from path text. No proposal here warrants a public API change or an opt-in.

The ordinary Cargo chain covered Unix C compilation and ar. Windows, cross builds, complex toolchain flags, arbitrary generated inputs, optional `cargo_dep_env` directories, VFS overlays, scoped native link effects and general literal escaping remain unproven. No final acceptance row is implied.
