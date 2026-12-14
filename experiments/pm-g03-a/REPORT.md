# G0.3 A · Generated crate identity

**Keep the configured hash for generated and staged roots. Leave G2 reuse open.** Both proposed replacements change a working program from `0 0` to `0 1` under fixed `strip`. The library rule has no observed way to tell whether another instance must coexist. An exception for generated-root reuse needs review. No G1 or product changes here.

## Decisive case

The [counter](fixture/diamond/BUILD.bazel.in#L57-L77) generates the same source twice under the same label. Each crate has a private atomic. Two [intermediate libraries](fixture/diamond/branch.rs) each call their own instance once. Swapping the order of the binary's dependencies leaves the results below unchanged.

| Design | Mapping | Rust StableCrateId per arm | Crate hash prefixes | Program |
| --- | --- | --- | --- | --- |
| Parent | strip | 18201441984323610406, 15799363132711563891 | 909998a7, 53c99327 | 0 0 |
| Selected | strip | 8522694634493307652 twice | 1c4685b6 twice | 0 1 |
| Selected | off | 8522694634493307652 twice | a7dd816f, 4cb0ac91 | StableCrateId collision |
| Recursive | strip | 2223107298179129496 twice | 7accceb5 twice | 0 1 |

The parent also prints `0 0` with mapping off. Selected under strip produces the same full compile action digest `3c95a139d5aa` and output SHA-256 `eef8779079d1` in both configurations. One hit the private disk cache. The [existing hash](https://github.com/hermeticbuild/rules_rust/blob/2ea8d0ade7437669b56f41d407a8598669447ffe/rust/private/utils.bzl#L213-L226) feeds [two flags](https://github.com/hermeticbuild/rules_rust/blob/2ea8d0ade7437669b56f41d407a8598669447ffe/rust/private/rustc.bzl#L1467-L1475). Rustc derives [stable identity](https://github.com/rust-lang/rust/blob/20ddd01716a87c0fcf06ae4752d85a4abc15bcdf/compiler/rustc_span/src/def_id.rs#L134-L179) from crate name and metadata among other inputs. It [reuses a matching crate hash](https://github.com/rust-lang/rust/blob/20ddd01716a87c0fcf06ae4752d85a4abc15bcdf/compiler/rustc_metadata/src/creader.rs#L554-L559) and [rejects conflicting registrations](https://github.com/rust-lang/rust/blob/20ddd01716a87c0fcf06ae4752d85a4abc15bcdf/compiler/rustc_metadata/src/creader.rs#L210-L227). Giving only the second instance a caller-selected `-Cmetadata=chosen-two` restores `0 0` under strip. Requiring that change would burden existing callers.

### Can the rule identify a transition?

Change only the [transition](fixture/diamond/variants.bzl) to assign `--platform_suffix=one` and `two` instead of setting `//diamond:flavor`. The parent still prints `0 0` and Selected still prints `0 1`. Two cqueries request both the direct counter and the diamond under different command-line suffixes.

| Command-line suffix | Binary configuration | Distinct target configurations of counter, including the direct request |
| --- | --- | --- |
| one | 12f66741a46ef7 | 12f66741a46ef7, 12440f2abe068e |
| two | 12440f2abe068e | 12f66741a46ef7, 12440f2abe068e |

The same two leaf configurations exchange roles. Each is both a direct request and a diamond arm in one invocation. Bazel keys [configured targets](https://github.com/bazelbuild/bazel/blob/fee2bf2d1c14bc2096068a4d46f1842472092044/src/main/java/com/google/devtools/build/lib/skyframe/ConfiguredTargetKey.java#L43-L65) by post-transition configuration. The internal affected-options list was empty in all four cases. [Only legacy naming populates it here](https://github.com/bazelbuild/bazel/blob/fee2bf2d1c14bc2096068a4d46f1842472092044/src/main/java/com/google/devtools/build/lib/analysis/starlark/FunctionTransitionUtil.java#L786-L791). The [rule configuration API](https://github.com/bazelbuild/bazel/blob/fee2bf2d1c14bc2096068a4d46f1842472092044/src/main/java/com/google/devtools/build/lib/starlarkbuildapi/BuildConfigurationApi.java#L34-L115) supplies no invocation baseline or incoming edge. A producer key computed from these values cannot merge these configurations across invocations and separate them inside the diamond. More content hashing or recursive sidecars with the same inputs cannot supply that missing distinction.

## Candidate comparison

The [fixture](fixture/diamond/BUILD.bazel.in) extends [G0.2 A](https://github.com/hermeticbuild/rules_rust/tree/6617c30074ef3f698ecd2d74f0dcc862871059c2/g02/a). Both diagnostics use `short_path` for generated roots and preserve the source-only path. They include fixture features, edition, flags and synthetic declared `rustc_env` values. Neither reads live environment values or adds action inputs.

- [Recursive](recursive.patch) projects Cargo's [recursive dependency metadata](https://github.com/rust-lang/cargo/blob/356927216a2d746168cf76e5e88cc3f4b58e029d/src/cargo/core/compiler/build_runner/compilation_files.rs#L700-L714) and [sorted identities](https://github.com/rust-lang/cargo/blob/356927216a2d746168cf76e5e88cc3f4b58e029d/src/cargo/core/compiler/build_runner/compilation_files.rs#L807-L820) into generated filenames. Each edge keeps the Rust alias, role and child output name. This propagates an inner feature change to the outer crate. Generated bytes are unavailable at analysis.
- [Selected](selected.patch) adapts R14 lines 686–701 and 918–944 from `rules_rust_path_mapping.patch` in archive `b3a2f6aac3a3`. Both wrapper invocations hash logical names, regular file contents and direct dependency artifacts with aliases and roles. This uses a diagnostic hasher, reads inputs twice under pipelining and omits unrelated archive machinery. It tests the selection strategy only.

| Diamond, both orders under strip | Parent | Recursive | Selected |
| --- | --- | --- | --- |
| Generated root, staged compile data, nested generated bytes | 11 22 | collision | 11 22 |
| Feature, nested feature, dependency label, alias swap, declared env | 11 22 | 11 22 | 11 22 |
| Handwritten feature variant | collision | collision | collision |

**Linking exception.** R14 lines 690–700 prefer eligible metadata. Line 655 adds that input even where linking also needs the full rlib. Transplanting only the predicate onto the parent's unchanged inputs fails for a generated `//diamond:plugin` proc macro. It stages `libchoice-589445186.rlib` and the probe cannot open `_meta/libchoice-589445186_meta.rlib`. This is a failure of the isolated predicate. The full archive was not tested. Parent and Selected pass. Selected follows [the consumer's actual selection](https://github.com/hermeticbuild/rules_rust/blob/2ea8d0ade7437669b56f41d407a8598669447ffe/rust/private/rustc.bzl#L976-L978) for `--extern` and avoids adding the extra metadata edge.

## Pipeline and cache

Both orders of Selected's nested diamond print `11 22`. Each outer metadata and full action reads the same inner artifact within its arm. Hashing that file couples the outer ID to both the artifact kind and bytes that differ between mapping modes.

| Pipeline | Inner input SHA-256 prefixes | Outer StableCrateId pair |
| --- | --- | --- |
| Enabled, strip | 65920b9ec42c, 686c8b6032b2 | 12176089198947732555, 1239018857392812094 |
| Enabled, off | a7b029bb9e26, 1e13cb9a5cef | 7440899263492172480, 11192418042278884410 |
| Inner disabled or all disabled, strip | 79297932be53, f8464827e888 | 9139881632290086233, 3608931949501971914 |

Prime `nested_left`, then build both binaries in another output base with a different client TMPDIR. In strip (Q → R) and off (R → R), both left metadata actions and the left rlib hit. Nine fresh actions include full codegen and both links. All twelve action and output digests match an independent cold run per mode.

**Cost of preserving the parent.** For `nested_left` and `data_only_left`, changing suffix P → U under strip re-executed five of five fixture Rust actions on the parent. Selected reused all five. Both hit all five in another output base when keeping U and adding an unused define. A mapped execution alone does not establish reuse.

On the full nested diamond, Selected reused ten mapped actions across suffixes R → T. Both final links ran with configured paths. The two dependency variants have different bytes under the same short name, triggering [Bazel's fallback](https://github.com/bazelbuild/bazel/blob/fee2bf2d1c14bc2096068a4d46f1842472092044/src/main/java/com/google/devtools/build/lib/analysis/actions/StrippingPathMapper.java#L331-L361). Changing the second generated value and expected assertion to 33 at suffix V retained five hits on the first arm. Both binaries printed `11 33`.

## Replay

Run `bash experiments/pm-g03-a/replay.sh` from this branch. The [script](replay.sh) exports `2ea8d0ade7437669b56f41d407a8598669447ffe`, applies patches only in scratch and prints the log directory. [Assertions](check.jq) compare execution logs and cquery JSON. `RUSTC_BOOTSTRAP=1` applies only to post-build `rustc -Zls=root` inspection. A cache hit can leave its intermediate rlib absent locally, so the script decodes the digest-matched cold outputs. Use only these synthetic inputs. Both diagnostics expose declared environment values in diagnostic arguments or hashes.

14 December 2026, macOS arm64, Bazel 9.3.1, rustc 1.100.1 (20ddd0171), Darwin sandbox, two jobs, private disk caches and a diagnostic Rustc/RustcMetadata opt-in. Some working links warned about SDKSettings.plist. No downstream override, remote execution, other platforms, custom wrappers, tree inputs or public API changes tested. These patches are counterexamples, unsuitable for integration.
