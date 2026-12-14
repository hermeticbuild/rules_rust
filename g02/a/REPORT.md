# G0.2 A · Generated crate identity and host macros

**Decision for review.** Keep the existing generated-root identity until a replacement preserves the working diamonds below. No automatic design tried here meets that requirement. A caller that knows its own transition can disambiguate these cases through an existing flag. Requiring that change would break existing users. Keep G2 open and retain the failing controls. No production files or public provider contracts change on this branch.

## Replay

Run `bash g02/a/replay.sh` from this branch in the HermeticBuild rules_rust checkout. It exports parent `2ea8d0ade7437669b56f41d407a8598669447ffe`, creates a scratch workspace, applies diagnostic patches only in exports, and checks expected successes **and failures**. Raw execution JSON and build transcripts are in the printed directory under `logs/`. The [fixture](fixture/diamond/BUILD.bazel.in) and [transition](fixture/diamond/variants.bzl) are self-contained. No downstream override was exercised here. The joint downstream pin is `1e9079dab900461a5a6933c8c2794e834b1fdaa7`.

14 December 2026 on macOS arm64 with Bazel 9.3.1, the default exported toolchains, Darwin sandbox and private disk caches. All mapping opt-ins here are diagnostic, applied by mnemonic to Rustc and RustcMetadata. Some successful links warned about a missing SDKSettings.plist. These experiments give no production opt-in or platform approval.

## What must remain distinct

The [library implementation](../../rust/private/rust.bzl#L198-L241) stages mixed inputs, then [hashes the root path plus label](../../rust/private/utils.bzl#L213-L226). Both [Rust flags](../../rust/private/rustc.bzl#L1467-L1475) inherit that number. The filename lets Bazel declare an artifact before execution. Rust uses metadata to distinguish crates that must coexist. Bazel separately keys executions on their arguments, declared inputs and other execution properties. Two different input digests make different cache entries but cannot by themselves disambiguate Rust symbols.

Two arms select the same leaf label through `//diamond:flavor` values `one` and `two`. Separate intermediate libraries call each arm in one binary. The test reverses dependency order. A check mark means both binaries printed **11 22**. Each cross denotes two compiler failures with colliding StableCrateId values.

| Only difference between variants | Parent | Short | Analysis | Bytes | Enriched | Explicit |
| --- | --- | --- | --- | --- | --- | --- |
| Generated root contents | ✓ | × | × | ✓ | ✓ | ✓ |
| Generated compile data beside a staged handwritten root | ✓ | × | × | ✓ | ✓ | ✓ |
| Same generated root bytes, different feature | ✓ | × | ✓ | × | ✓ | ✓ |
| Same generated root bytes, different direct dependency label | ✓ | × | ✓ | × | ✓ | ✓ |
| Same generated root bytes and direct label, different generated dependency bytes | ✓ | × | × | × | × | ✓ |
| Handwritten feature variant, already broken on the parent | × | × | × | × | × | ✓ |

- **Short** keeps source filenames unchanged and uses `short_path` for generated roots. It applies only the utils.bzl hunk of [input-bytes.patch](input-bytes.patch).
- **Analysis** adds [crate features and dependency labels](choices.patch). This cannot see the generated file contents.
- **Bytes** adds a second Rust metadata argument based on the contents of declared source and compile-data files to Short. The experiment reads those files in the wrapper for derived roots. This requires a wrapper flag, duplicates reads in pipelined builds and has no guarantee for custom wrappers. It omits dependency identity and compile options.
- **Enriched** combines Analysis and Bytes. The nested case still fails. Adding more local fields cannot resolve two otherwise identical parents that depend on different instances of one label.
- **Explicit** uses Short with caller-supplied `rustc_flags = ["-Cmetadata=chosen-two"]` only on the second leg. This control demonstrates the information a transition author has. It requires a declaration on every affected crate. No implicit migration is proposed.

The two target instances generating `diamond/value.rs` have the same File owner, short path and tool-configuration flag. Bazel's [configuration.short_id](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/starlarkbuildapi/BuildConfigurationApi.java#L79-L96) distinguished them but also changed for irrelevant flags. For the default target, suffix A, suffix B and B plus an unused define yielded `bbfc2f6`, `dc58674` and `74ebad4`. Parsing a directory's transition tag would couple identity to a [version-specific naming scheme](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/analysis/config/OutputPathMnemonicComputer.java#L160-L204) that explicitly excludes some configuration options.

**Nested case.** Enriched gave both instances of `//diamond:nested` the same Rust disambiguator. Both saw `--extern=choice=bazel-out/cfg/bin/diamond/_meta/libchoice-3345590695_meta.rlib`. The two actual input SHA-256 prefixes were `36e0670eaa30` and `1b73f48fcc17`. The label, path and outer source bytes were identical. Both outer metadata and outer full compilation consumed the *same* inner artifact within each leg. With pipelining disabled only for the inner target, both outer actions instead read the same full rlib per leg (`96133cb2a0b2` and `d70e601cef1d`). With pipelining off globally only full actions ran. This matches [artifact selection](../../rust/private/rustc.bzl#L279-L292) and [the library default](../../rust/private/rustc.bzl#L833-L854). Hashing all selected dependency files would couple identity to pipeline mode and require reading potentially large full libraries. This was not implemented.

Even Explicit does not recover all reuse. The two generated leaves have the same basename. Suffix D to E reuses their compiles, but differing bytes under the same stripped name force [Bazel's collision fallback](https://github.com/bazelbuild/bazel/blob/9.3.1/src/main/java/com/google/devtools/build/lib/analysis/actions/StrippingPathMapper.java#L346-L361) in the final consumer. Both configured search directories are then needed. The parent originally had distinct basenames and could map that consumer.

## Partial cache and generated data

The generated leaf declares `TMPDIR=/fixed` and never reads it. Prime requests only middle. A second output base with a different client TMPDIR requests the final binary. In strip, Q to R hit the leaf metadata and middle rlib while the generated full compile and final link ran. The same sequence with mapping off used suffix R both times and hit those same two actions. The programs printed **47 7**. The mixed binary matched an independent full build in each mode. [Cache assertions](cache.jq) compare execution digests and actual output bytes by digest. A separate R to T reuse control hit all five actions including the staged handwritten crate.

| Mode | Metadata execution | Full execution | Client output SHA-256 |
| --- | --- | --- | --- |
| strip | 3403bef84b56 | ce514879bc6e | 1349004106c5 |
| off | 301eb6ec586b | a1c1eb64071c | 1eedf47d8ead |

This demonstrates why the archived live-environment fingerprint is unnecessary for this fixture. It does not rescue the Bytes design.

## Host edge

The [host macro](fixture/expand.rs) reads the generated file beside its library at expansion time. The fixture derives that directory from the consumer's inline `--extern` solely for the test. The same `//:common` label returns 41 for the fastbuild target and 29 for the opt host, selected via a fixture feature. Another consumer receives a target decoy containing 7 at the same stripped path as the host asset. The former consumer mapped, the latter fell back. Both binaries printed **41 29 9**, then **41 29 13** after changing only the host asset. Compiler input logs include both configured copies for the fallback case. This exercises [proc macro data propagation](../../rust/private/rustc.bzl#L266-L274). It does not address native dynamic libraries or macros recording their own sandbox paths.

**Independent parent defect.** A host-only build script emits the intentionally invalid `cargo:rustc-cdylib-link-arg=-Wl,-G02_HOST_ONLY`. Both strip and off pass it to the target shared library through the proc macro. A direct target dependency on the script is the positive control for forwarding. Both linkers rejected the argument. Removing only the script dependency of the proc macro let the indirect target link while the direct target still failed. [BuildInfo propagation](../../rust/private/rustc.bzl#L296-L301) crosses the host boundary and [the target cdylib reader](../../rust/private/rustc.bzl#L3431-L3438) accepts all transitive cdylib flags. Keep the existing failure separate. If the handoff is changed, retain host execution inputs including OUT_DIR and limit target directives to target dependencies. No broad pruning was tested.

Remaining work includes a compatible identity decision, host-only directive disposition, tree and external sources, custom target JSON, native macro dependencies and other platforms. Re-run the failing cases on any proposed replacement. The diagnostic patches are counterexamples, unsuitable for integration.
