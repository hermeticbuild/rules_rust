# Path mapping

A library can be built twice just because two Bazel configurations put its
inputs under different output directories. Path mapping gives eligible
actions a common view of those files. If the rest of the action matches,
Bazel can reuse the result, including across machines sharing a remote cache.

- **Using the standard rules?** Check the [requirements](#requirements),
  then [try one target](#try-one-target).
- **Maintaining BUILD files?** Start with [declared inputs](#pass-files-by-label),
  [Cargo build scripts](./cargo.md#passing-paths-between-build-scripts)
  and [when to opt out](#when-to-opt-out).
- **Writing rules or toolchains?** Review the [provider contract](#custom-rules)
  and [toolchain and wrapper requirements](./rust_toolchains.md#path-mapping).
  Some interface changes apply even with stripping disabled.
- **Investigating a missed cache hit?** Check [why an action stays configured](#why-an-action-stays-configured)
  or [compare the two executions](#check-for-reuse).

> **Check what the build selects.** A search can find a different archive
> after two directories merge. Generated code can also open a different
> file if it saves a path from another action. Both builds can succeed.
> Check [directory searches](./rust.md#native-library-searches-with-path-mapping)
> and [generated source](#generated-source) before enabling this project-wide.

## Requirements

Use Bazel 9 with sandboxed or remote execution for this feature. Start
with 9.4.0 if you use stamping. In both layouts, Bazel must also allow
the repository providing `@rules_rust` to call `actions.transform_version_file`.
When the `rules_rs` extension supplies the repository, check that Bazel
allows `rules_rs` at `rust/private`.

| If your build uses | What to check |
| --- | --- |
| Stamping | Bazel 9.4.0 includes the [workspace status fix](https://github.com/bazelbuild/bazel/pull/33457). On 9.3.3, backport [#33156](https://github.com/bazelbuild/bazel/pull/33156) or equivalent behavior. |
| Generated paths from a C++ toolchain | Bazel must map the tool, arguments and environment returned by `cc_common` during argument expansion. Bazel 9.4.0 still needs the relevant changes from [#30789](https://github.com/bazelbuild/bazel/pull/30789) or equivalent behavior. This can affect Rust links, Cargo scripts and bindgen. |
| C++ feature flags and environment entries | The toolchain must identify [which operands are paths](./rust_toolchains.md#native-toolchain-paths). Upgrading Bazel alone cannot fix strings that conceal paths. |
| Prost code generation | Protobuf controls mapping of `GenProto`. Version 38.0-rc1 supports it. With 37.1 generation keeps configured paths and the Rust compiler can still map. |
| Independently pinned extensions | Keep each extension's rules and tools together. See [using both rulesets](#using-both-rulesets) if overriding the core repository in `rules_rs`. |

For Bazel 9.3.3 with stamps and generated C++ tools, use both backports.
Without the first, Bazel can misinterpret a workspace status filename as a
configuration directory. Without the second, rustc may still look for
the linker in the configured directory. This can affect a pure Rust
target. On macOS, for example, building the compiler wrapper itself can
fail with `linker …/wrapped_clang not found` before rustc sees your crate.
The rules do not detect either fix. Check with the maintainer of your
Bazel distribution.

The integration keeps the existing module dependencies. For example,
the root module already requests `rules_cc` 0.2.28. There is no general
requirement to upgrade protobuf to map Rust compilation. Dependencies
can resolve to newer versions in your graph. Check `bazel mod graph` if
the behavior differs from the versions above.

## Try one target

Choose a target that builds successfully with stripping off. Prefer one
that reads generated data or links a native dependency. Try the same
build with the [Bazel output path setting](https://bazel.build/reference/command-line-reference#flag--experimental_output_paths).

```sh
bazel build --experimental_output_paths=off //app:server
bazel build --experimental_output_paths=strip //app:server
```

Run the binary or its tests in each mode. Check a value that depends on
the selected library or generated input. For repeated use, add a named
configuration to `.bazelrc` and pass `--config=mapped`.

```text
build:mapped --experimental_output_paths=strip
```

The Bazel setting defaults to `off` and applies to the whole build.
If you already enable it for another language, eligible Rust actions
can change on upgrade. There is no separate Rust switch. Use
`--experimental_output_paths=off` to restore configured execution.
This keeps the upgraded tools and their interfaces. Switching modes in
one output base is best effort. If the behavior changes when switching,
repeat each build with a fresh `--output_base` to rule out old local state.

## What changes inside an action

Suppose two configurations build the same generated input. Outside the
actions Bazel keeps their outputs separate. Inside each mapped action a
path can look like this.

```text
Configured path in A    bazel-out/k8-fastbuild-A/bin/pkg/config.h
Configured path in B    bazel-out/k8-fastbuild-B/bin/pkg/config.h
Mapped path in either   bazel-out/cfg/bin/pkg/config.h
```

The rule tells Bazel which actions can handle this. Bazel decides for
each action, including each execution of a tool in a different configuration.
If two distinct inputs would occupy the same file path, Bazel can keep
the original layout for that action. A build script, a compiler producing
early metadata and the compiler producing the full library may therefore
see different paths in one build. The same applies when a script's output
comes from the cache.

Bazel can adjust a file passed as an argument. It cannot change a path
written inside that file. Keep the identity of the input until the action
that opens it can resolve the path. This is why a script can pass a header
through Cargo metadata, while storing an arbitrary absolute filename in a
text file can break.

## Which actions can map?

Eligibility means the action can use mapped paths. It does not guarantee
a cache hit. The [checks below](#why-an-action-stays-configured) explain
common reasons an individual action keeps its configured layout.

| Action | Coverage and boundaries |
| --- | --- |
| Rust compilation (`Rustc`) | Libraries, binaries, procedural macros, static and dynamic libraries, including generated and staged sources. Includes compiling `build.rs`, compiling Prost output and bootstrap builds of the compiler wrapper. |
| Metadata (`RustcMetadata`) | Separate metadata actions, when enabled. The full compilation and metadata can fall back independently. |
| Test binaries | Both standalone `rust_test` and tests that recompile a crate. Running a test is a separate action. |
| Stamp environment and source normalization | `RustStampEnv` and `RustNormalizeSources` can map separately. Workspace status files have no configuration directory and must keep their names. Only the full compile writes self-profile output. |
| Rust-owned links | Includes supported native links, linkstamps and WebAssembly. A separate `CppLink` follows the C++ rules' policy even if rustc produced a mapped object. Check [library selection](./rust.md#native-library-searches-with-path-mapping) before enabling. |
| Running `build.rs` (`CargoBuildScriptRun`) | Includes the target configuration query, generated native tools, flags, environment and supported Cargo output paths. [Cargo examples](./cargo.md#passing-paths-between-build-scripts) |
| Prost (`GenProto`) | Depends on protobuf support. Generation, descriptor production and Rust compilation can have different eligibility. |
| bindgen (`RustBindgen`) | Clang, headers and generated bindings. The consuming crate can remain configured. [Bindgen limits](#bindgen) |
| Python and WebAssembly generators | PyO3 stub generation (`PyO3StubGen`) and the wasm-bindgen CLI (`RustWasmBindgen`). This says nothing about a particular Python FFI build script or browser execution. |

Test execution, the separate Wasm test compilation path, Clippy, rustdoc,
doctests, unpretty and Miri have no new mapping guarantee. Project discovery
for rust-analyzer [requests generated inputs](./rust_analyzer.md#generated-inputs)
so they are available to the editor. It does not enable mapping for the
editor itself.

## Pass files by label

Suppose `:asset` generates a file read by `include_bytes!(env!("ASSET"))`.
Give the compiler the input and ask Bazel for the path to that same input.

```starlark
load("@rules_rust//rust:rust_library.bzl", "rust_library")

rust_library(
    name = "client",
    srcs = ["lib.rs"],
    compile_data = [":asset"],
    rustc_env = {"ASSET": "$(execpath :asset)"},
)
```

This fixes where the compiler looks for `:asset`. If the file is generated,
the rule can stage `lib.rs` next to it. In that case the compiler can map
and still produce a different [library name](#generated-crate-identity)
for each configuration.

A generated environment file containing `MODE=release` works in either
layout. A line such as `ASSET=${pwd}/bazel-out/k8-fastbuild/bin/pkg/asset`
can point at a missing file. Expanding `${pwd}` changes only the working
directory. Both checked-in and generated `rustc_env_files` must work in
either layout. This includes files inherited by tests. When moving a key
to `rustc_env`, remove it from the env file so the file cannot override it.

- Use `$(execpath …)` or `$(location …)` in `rustc_flags` or `rustc_env`.
  Their plural forms work too. For a large set of files, prefer a declared
  directory or tool runfiles to a very long environment variable.
- `rustc_flags = ["@$(execpath :options)"]` maps the response file's
  name. If the file contains `@bazel-out/<config>/bin/inner.args`, move
  that reference to `rustc_flags` as `"@$(execpath :inner)"` and declare
  the input.
- Avoid `$(BINDIR)` and `$(GENDIR)` here. They describe a directory
  without identifying an artifact. Do not rely on an automatic fallback.
  A hardcoded path in a build-wide `extra_rustc_env` override can also
  replace a valid target location. Select the input on the target instead.
- Keep a generated location and a stable stamp in separate variables.
  For example, use `ASSET` and `VERSION` instead of putting
  `$(execpath :asset)` and `{STABLE_VERSION}` in a single value.

### Generated source

A build script may generate `bindings.rs` and a data file. If it writes
an `include_bytes!` path that climbs out of its output directory into
another target's tree, a compiler using a different layout can read the
wrong copy. Keep the generated files together in the script's `OUT_DIR`.

```text
OUT_DIR/
  bindings.rs    // contains include_bytes!("schema.bin")
  schema.bin
```

In the crate, load the generated source with
`include!(concat!(env!("OUT_DIR"), "/bindings.rs"));`. If another rule
owns the data, pass its location to the reader instead. An exported
`macro_rules!` macro can use `env!("ASSET")` where it expands, with
`compile_data` and `rustc_env` on the consuming crate. Avoid emitting a
literal path into the macro body. For a procedural macro that opens the
file itself, see [macro runtime data](./rust.md#procedural-macros-that-embed-generated-paths).

## When to opt out

Use `tags = ["no-rust-path-mapping"]` on the target that needs the
configured layout. It does not disable every action below that target.

| Situation | Where to put the tag |
| --- | --- |
| A compiler reads a user env file whose writer always uses configured paths | The consuming Rust target. The input must already be declared. |
| A script saves a path in generated source or opaque `DEP_*` metadata | The producing `cargo_build_script`. Check each forwarding script and reader. A reader-only opt-out can leave a mapped writer. |
| Code embeds a filename for a later read | The embedding crate or helper. For a literal exported by a declarative macro, also check the final reader. Both must agree on the underlying configuration. |
| A library search can pick another archive or Rust dependency | The crate selecting it, including an earlier `rlib` or test compilation. Prefer isolating the competing files. |
| A test recompiles a tagged library | The wrapped library's opt-out is respected. Tag the `rust_test` itself for a test-only restriction. |
| A Prost library needs configured compilation | The `proto_library` owning the source. Its aspect reads the tags there. Tagging `rust_prost_library` has no effect. |

If the competing data comes from a procedural macro, tagging the macro
can protect multiple importing compilers. It can also reduce sharing in
unaffected crates. Prefer separating the directories when you control them.

The tag applies to the Rust compilation and Cargo paths described above.
Do not assume it also disables independent generators or C++ actions.
An opt-out cannot stage an undeclared file, make two configurations the
same or preserve an absolute path into another sandbox. If you cannot
isolate the affected actions, use `--experimental_output_paths=off`.
Never force `supports-path-mapping` past the rules' checks.

## Why an action stays configured

When the rule detects a restriction, it keeps the original layout for
the affected action. Bazel can independently decline mapping, for example
when the script and its runner bring different binaries for the same tool
to one path. For a tool such as NASM this can happen without any change
to the crate. Do not remove required tool inputs to recover a cache hit.

| What you see | Check first |
| --- | --- |
| Both Rust compiler actions stay configured | Unresolved locations, generated paths in toolchain or extra compiler flags, lint files, a caller that bypasses environment expansion, a tagged macro dependency or a Cargo file without a portability guarantee. Even a literal resembling an output path can conservatively disable mapping. |
| A generated path in an environment variable disables mapping | With stamping on, a possible stable placeholder in the same value is enough, even if the key is absent. A volatile-only stamp or a separate stamp variable is fine. Deferred values cannot contain a newline in the name or value, or end with a carriage return or backslash. This line format also applies to linker environment values. |
| Only the wrapped test stays configured | An inherited `rustc_env` path has already been expanded. Set the location on the test using its declared input. A tagged linked library or a custom forwarder missing `DepInfo.requires_configured_runtime` can also keep the test configured. |
| The bootstrap build stays configured | The minimal launcher used to build `process_wrapper` cannot read deferred compiler or linker values through `--env-file`. |
| A build script or its consumers stay configured | Check [Cargo restrictions](./cargo.md#when-a-build-script-stays-configured). The script can require a configured tool yet export usable paths. The converse is also possible. |
| A native link stays configured | Check raw link flags for output paths, shared libraries across output roots and runtime library identities. See [native links](./rust.md#shared-libraries-and-runtime-paths). |
| A Wasm compilation stays configured | A literal sysroot in a flag such as `-Clinker=$(RUST_SYSROOT)/…/rust-lld` can pin both compiler actions. Use the toolchain's linker. Use `rust_shared_library` for the shared-library route. |

A setting on one crate can affect other crates. For example, a dependency
can re-export a procedural macro, so its consumers may keep configured
paths even if no source in that particular build calls the macro.

### Bindgen

The generator and the native link are separate. With `wrap_static_fns = True`,
bindgen writes a literal include into generated C. A generated entry header
keeps generation configured. If C++ compilation can map independently, pass
a checked-in header that includes the generated header by its public name.
Declare both through `cc_lib`. Configured paths in propagated defines or
environment values that cannot be deferred can also prevent mapping.

With the default `merge_cc_lib_objects_into_rlib = True`, the generated
native search file can keep the Rust compiler and downstream readers
configured even when bindgen maps. Disabling merging changes how the
native objects are packaged. Only do that if the resulting link is correct.

## Using both rulesets

If you use the repositories provided by `rules_rs`, the default `use_repo`
setup keeps the Prost aspect and its wrapper together. When supplying a
separate `rules_rust` module, direct the extension to that repository.
Older wrappers cannot read `--dep_package_info`, even with stripping off.

```starlark
rules_rust_ext = use_extension("@rules_rs//rs:rules_rust.bzl", "rules_rust")

override_repo(
    rules_rust_ext,
    rules_rust = "rules_rust",
)
```

Only projects using the following `rules_rs` integrations need to check
the corresponding changes.

- For the [project generator](https://github.com/hermeticbuild/rules_rs/pull/438),
  pass the toolchain JSON by declared location instead of writing its
  configured path into an environment file.
- The [rules_rs bindgen rule](https://github.com/hermeticbuild/rules_rs/pull/440)
  needs its own deferred Clang arguments. If a virtual include directory
  stays configured while its header maps, try `--platform_suffix=asan`
  instead of `--platform_suffix=+asan`. A plus sign can prevent Bazel
  from recognizing the path.
- The [Miri toolchain](https://github.com/hermeticbuild/rules_rs/pull/472)
  must forward the wrapper's runfiles even with mapping off. Check any
  separate compiler that reads indexed Cargo files directly. Leave
  `generated_crate_variant` at zero for Miri unless the host compiler
  computes the same names for staged procedural macros. A mismatch can
  request a nonexistent library even with stripping off.

## Check for reuse

Use a target built remotely or in a sandbox and two builds that differ
only in an output suffix. Keep the toolchain, sources, target platform,
execution platform and cache settings identical. For a small target you
can capture Bazel's JSON execution logs this way.

```sh
logs=$(mktemp -d)
bazel build --experimental_output_paths=strip --platform_suffix=trialA \
  --execution_log_json_file="$logs/server-A.json" //app:server
bazel build --experimental_output_paths=strip --platform_suffix=trialB \
  --execution_log_json_file="$logs/server-B.json" //app:server
```

1. Match the same target and action in both logs. Include only outputs
   whose configured paths actually moved. One label can have several
   configurations. Check execution tools separately.
2. Inspect the executed command, including response files. Look for an
   input or output under `bazel-out/cfg/`. An `aquery` showing
   `supports-path-mapping` establishes eligibility only.
3. For a remote cache, compare the action digests and the second build's
   cache result. Equal digests allow reuse. A hit also requires the result
   to be present and readable. Compare bytes and execution time saved,
   especially for large crates. A new compiler wrapper can cause a
   one-time cold cache across many targets.
4. Change an input the crate actually uses. Check that the affected action
   reruns or finds a matching result for the changed input, and that the
   resulting program sees the new value. For links, exercise a symbol from
   the intended library.

Keep execution logs private. They can contain arguments and environment
values. For large graphs, prefer compact logs or your remote execution
service's action comparison.

### Mapped actions with different keys

Check output names first, then arguments, environment, tool binaries and
input digests. Follow the first differing input back to its producer.
An upstream change in a generated library can affect many consumers.
Common examples include a configured runtime search path, an object name
or value produced by a linkstamp, a fallback path for an absent Cargo
directory, or a filename recorded inside generated code. Cache keys
outside Bazel, such as a package cache for native extensions, must also
account for changes to the rules, toolchain and crate identity.

If a crate is built twice and its outputs must be byte-identical, check
the filenames embedded in both copies. For example, an included Rust file
under `OUT_DIR` can change the bytes of a library and then the cache key
of a dependent. If the file contents are identical and only their display
names differ, consider a crate-local `--remap-path-prefix` for that directory
in both builds. Check that nobody reopens the remapped name. This changes
the recorded filenames without making the two compiler actions share a key.

### Generated crate identity

Rust uses crate identity to distinguish types and static storage. Two
configurations of the same generated library might both be linked into
one process. If each owns an independent counter, incrementing the first
must leave the second at zero. Giving both copies the same identity can
silently make them share the counter.

By default, `--@rules_rust//rust/settings:generated_crate_variant=0`
keeps the configured identity for generated or staged crate roots,
including Prost. Staging means a rule has placed a source in the output
tree, even if the original was checked in. The configuration can then
affect the library name and rustc metadata despite path mapping.

Consider [`client`](#pass-files-by-label) above with a generated `:asset`.
To keep relative includes working, the rule puts a symlink to the
checked-in `lib.rs` beside the generated file. Both builds can pass
`bazel-out/cfg/bin/pkg/lib.rs` to rustc yet use different
`--codegen=metadata` and `--codegen=extra-filename` values. Changing the
filename alone changes the cache key. The same effect can spread to
users of `client`.

A positive variant uses the root's short path, the target label and
the chosen number. Compatible copies can then use the same identity
across configurations. Use it only after auditing all copies that can meet,
including native links, nested dependencies and execution tools. Give
independent copies distinct positive integers on their dependency edges,
for example `1` and `2` in the transitions that create those copies,
or leave them at zero. Do not assign one positive number to an entire
workspace just to improve hit rates. Identical top-level source bytes
alone do not prove compatibility. Check names for collisions between
different owners too.

A positive value propagates to execution configurations and changes the
generated crate ABI even with stripping off. Rebuild producers and
consumers together. Unstaged source roots keep their existing identity.
Custom rules that compute library names must use the same setting as
the producer. For example, an aspect calling the private
`determine_output_hash` helper needs to pass `ctx.rule.attr` as its
third argument to see the variant.

### Pipelined compilation and E0460

With pipelining, one action emits early metadata so dependents can start
before the full library finishes. A collision with just one action's
output can make the same generated source appear under two paths. If rustc
reports `E0460` or a possibly newer version of a crate, compare the paths
used for that dependency by `RustcMetadata` and `Rustc`. If they differ,
set `disable_pipelining = True` on the affected `rust_library`. Its
dependents then use the full library. For Prost, opt out the owning
`proto_library` instead.

### Debugging and platform limits

Generated and staged paths can appear as `bazel-out/cfg/...` in diagnostics,
`file!()` and debug information. Native code built by a script can expose
the same difference through `__FILE__`. Check tests that assert exact
source names. Tests that inspect argv should distinguish arguments sent
to the wrapper from those sent to rustc. A path can occur in both.

For a debugger, map the recorded prefix to the output directory of the
**matching configuration** for that session. A global `bazel-bin` alias
can point at the wrong build. If code reopens the recorded filename,
fix the lookup before changing display names. A global
`--remap-path-prefix` can break valid sibling reads.

Exercise your target and execution platforms before rolling out. Include
the following checks when they apply.

- Native Windows execution remains unverified. Check path separators,
  DLL loading and command length. Hundreds of explicit locations can
  exceed a platform's limits.
- Check Apple library names beyond macOS, especially when a procedural
  macro loads a runtime library from the cache.
- For bindgen, check any split between the launcher's execution platform
  and Clang's. For Prost, check descriptor path separators across platforms.
- Run browser tests separately from Node.js. A successful Linux build
  does not establish support for distributed ThinLTO, musl shared
  libraries, custom JSON targets, WASIp2 or wasm64.

## Custom rules

Prefer forwarding the original providers. A rule that delegates to the
standard Rust rules and preserves their inputs usually needs no changes.
If you construct actions or providers yourself, check these boundaries.

- Pass a Bazel `File` through `Args` for a generated path. A path
  interpolated into a string during analysis can keep the original
  configuration. Declare the input as well. If a whole flag needs several
  files, assemble it during argument expansion.
- Preserve the [Cargo file owner and directory table](./cargo.md#custom-buildinfo-producers).
  A caller rebuilding `BuildInfo` is responsible for both, even if it
  only forwards a file from another dependency.
- Preserve the [two procedural macro requirements](./rust.md#procedural-macros-that-embed-generated-paths)
  when rebuilding `DepInfo`. A crate that runs a macro and a helper that
  will run inside a macro need different information.
- `CrateInfo.rustc_env` still contains configured strings. Do not copy
  them into an independently mapped action expecting Bazel to rediscover
  the original files. Preserve `CrateInfo.compile_data_targets` as targets
  for location expansion. If a custom provider supplies only labels, put
  the original files in `compile_data` too. Relative includes may use a
  staged copy while `$(execpath …)` still names the original.
- If you implement a [custom toolchain](./rust_toolchains.md#path-mapping),
  keep the wrapper's runfiles and use the matching compiler wrapper and
  Cargo runner, including when mapping is off.
