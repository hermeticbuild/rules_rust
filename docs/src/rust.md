# Rust rules

The core Rust rules for building and testing libraries, binaries, and procedural
macros. Each rule is documented on its own page; this page is an overview of what
each rule does and when to use it.

All rules are loadable from `@rules_rust//rust:defs.bzl` or from their individual
`.bzl` file (e.g. `@rules_rust//rust:rust_binary.bzl`). Loading from the
individual file is preferred for new code.

## Core rules

The rules below are the primary entry points for compiling Rust code. They map
directly to the crate types Cargo produces.

- [rust_binary](./rust_binary.md) — Build a Rust executable (`--crate-type=bin`).
- [rust_library](./rust_library.md) — Build an `rlib` (`--crate-type=lib`) that
  other Rust targets can depend on.
- [rust_static_library](./rust_static_library.md) — Build a `staticlib`
  (`--crate-type=staticlib`) for linking Rust code into a C/C++ binary.
- [rust_cdylib_library](./rust_cdylib_library.md) — Build a `cdylib`
  (`--crate-type=cdylib`) for use as a shared library from C/C++ or other
  languages.
- [rust_dylib_library](./rust_dylib_library.md) — Build a `dylib`
  (`--crate-type=dylib`) for use as a shared library with the unstable Rust ABI.
- [rust_shared_library](./rust_shared_library.md) — Convenience alias over
  `rust_cdylib_library`.
- [rust_proc_macro](./rust_proc_macro.md) — Build a procedural macro crate
  (`--crate-type=proc-macro`) that other Rust targets can consume as a compile-time
  plugin.
- [rust_test](./rust_test.md) — Compile and run a Rust test binary. Can wrap a
  `rust_library`/`rust_binary` (via `crate = ...`) to run its inline `#[test]`s,
  or compile a standalone test binary from its own `srcs`.

## Path mapping

Start with the [requirements and first build](./path_mapping.md).
The following cases need special attention because code or a linker
opens a path by name after the build graph has been created.

### Native library searches with path mapping

Bazel's experimental path stripping can put files from different configurations
in one directory. A successful build can then link the wrong library. For
example, suppose rustc searches `early/` before `late/` for `libpicked.a`.
The target supplies `early/libfirst.a` and `late/libpicked.a`. If a procedural
macro brings `early/libpicked.a` as execution data, stripping can put that
archive first in the search. All three file paths are distinct, so Bazel's
file collision check allows this layout.

The competing file can also be inside a directory artifact. Check what
is present in the search directory, including data brought in by tools.
Even an initially empty directory can gain a library that shadows a system
one. The same issue can affect rustc's dependency search. Two versions of
a Rust `.rlib` can become visible in the same directory under different
filenames. Checking only for duplicate basenames misses both cases.

Keep unrelated archives in separate directories below the configuration
prefix. Otherwise, add `tags = ["no-rust-path-mapping"]` to the crate that
selects the archive. An `rlib` can bundle it before the final link, so tagging
only the binary may be too late. If a Cargo build script also depends on the
directory layout, check the [script and its readers](./path_mapping.md#when-to-opt-out)
or use `--experimental_output_paths=off` for the build.

When two explicitly linked static archives share a lookup name, the
rules can give them distinct aliases without requiring unstable rustc
options. This avoids conflicts with known link inputs. It cannot reserve
names hidden inside a script's output tree. Avoid the private naming
pattern `libfoo-rules_rust-0.a` in generated archives.

Thin archives store paths to their members. If another action reads
the archive, those paths can refer to the writer's layout. Prefer a
full archive or keep the affected chain configured. Likewise, avoid
embedding a generated path verbatim in a library name for a later link.
If an inherited Cargo search cannot find a transitioned archive even
with mapping off, check that the referring script and the archive agree
on the directory. Use a private `OUT_DIR` or a declared native dependency.

### Shared libraries and runtime paths

A library can link successfully yet fail when it is loaded. For example,
an ELF shared library without a `SONAME` (its runtime name) can leave
its full path in the executable. Outside the action a loader cannot
use a sandbox path such as `bazel-out/cfg/bin/pkg/libhelper.so`.

For links driven by rustc, the rules keep configured paths for these cases.

- A dependency's literal link flag contains an output path, for example
  an order file in `-Wl,-order_file,...`. Prefer a toolchain feature
  with a [declared path operand](./rust_toolchains.md#native-toolchain-paths).
- A generated shared library in another output root needs a relative
  runtime search path, or a dynamic `alwayslink` input is passed by full
  path. The rule cannot inspect the binary during analysis, so some
  libraries with a valid `SONAME` also stay configured.
- An Apple `cdylib` can record the output path as its install name.
  A Rust `dylib` on macOS instead gets an `@rpath` name.

Check startup as well as linking. When rustc loads a procedural macro,
it is itself a runtime consumer. The rules propagate known native
runtime restrictions to the compiler that loads it. If you manually
stage libraries, verify their loader names and declare the runtime files.
When the final link is a separate `CppLink`, the C++ rules decide its
eligibility.

If a target `cdylib` unexpectedly receives a host script's
`cargo:rustc-cdylib-link-arg` through a macro, check the same build with
stripping off. This can happen independently of path mapping.

### Procedural macros that embed generated paths

With Bazel path mapping, a generated file can have different paths when a
procedural macro is compiled and when it runs inside another crate's compiler.
For example, a helper might use `file!()` in generated code and the macro might
later read a sibling file. Prefer embedding the contents with `include_str!`
or resolving the path during expansion.

If the code cannot be changed, add `tags = ["no-rust-path-mapping"]` to the
macro or helper **that embeds the path**. The file must still be a declared
input at expansion time, for example through the helper's `data`.

For helpers linked by native symbol, declare the file in the macro's `data`.
If an intermediate rule such as `cc_library` exposes only `CcInfo`, tag the
macro too because that rule cannot forward the helper's Rust runtime requirement.

The tag preserves configured paths for that crate and for crates that may
expand the macro. A library can re-export a macro, so even downstream crates
that never use it may lose cache sharing across configurations. Do not force
`supports-path-mapping` on these actions.

For example, consider `app → derive → helper`. The compiler for `app`
loads `derive`. The code in `helper` runs inside that compiler, even
though `helper` itself never expands a macro. Custom rules reconstructing
`rust_common.dep_info` must preserve two optional `DepInfo` fields.

- `requires_configured_runtime` follows the code linked into `derive`.
  Set it when this code needs configured paths while it runs.
- `proc_macros_require_configured_paths` follows the macro to `app` and
  possible re-exports. Set it when a reachable macro needs configured
  paths while expanding in this compilation.

If a macro only needs a data file at expansion time, look it up in the
reader's layout. A tag cannot make an absolute path into a previous
action's sandbox portable.

## Additional rules

Non-core rules that ship in the same ruleset:

- [rust_library_group](./rust_library_group.md) — Group several `rust_library`
  targets so they can be depended on as a single unit without generating an
  intermediate `rlib`.
- [rust_lint_config](./rust_lint_config.md) — Declare a reusable set of `rustc`,
  `clippy`, and `rustdoc` lint levels that can be attached to other rules via
  their `lint_config` attribute.
- [rust_test_suite](./rust_test_suite.md) — Convenience macro that expands into
  one `rust_test` per source file, sharing a common set of dependencies. Useful
  for `tests/**.rs` layouts that mirror Cargo's integration-test directory.

## Related pages

Rules that layer on top of the core rules live on their own pages:

- [rustdoc](./rustdoc.md) — Generate and test Rust documentation.
- [clippy](./clippy.md) — Run [Clippy](https://github.com/rust-lang/rust-clippy)
  over Rust targets.
- [rustfmt](./rustfmt.md) — Run [rustfmt](https://github.com/rust-lang/rustfmt)
  over Rust targets.
- [unpretty](./unpretty.md) — Emit `rustc -Zunpretty=...` output for a crate.
- [cargo](./cargo.md) — `cargo_build_script` and related Cargo-compatibility rules.
- [rust_analyzer](./rust_analyzer.md) — Generate a `rust-project.json` file for
  the [rust-analyzer](https://rust-analyzer.github.io) IDE server.
- [Rust Toolchains](./rust_toolchains.md) — Declare and register Rust toolchains.
