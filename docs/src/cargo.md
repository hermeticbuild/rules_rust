# Cargo

Rules for interoperating with tooling from the [Cargo][cargo] ecosystem — most
importantly, Cargo [`build.rs` scripts][build_scripts]. These rules let a Bazel
build consume the same crate-side conventions that Cargo uses (build scripts,
generated env vars, `[lints]` tables) without switching build systems.

[cargo]: https://doc.rust-lang.org/cargo/
[build_scripts]: https://doc.rust-lang.org/cargo/reference/build-scripts.html

## Rules

- [cargo_build_script](./cargo_build_script.md) — Compile and run a crate's
  `build.rs`, then pass the emitted Cargo instructions (called *directives*)
  to the relevant actions. For example, `cargo:rustc-env` sets a variable
  for rustc. Declare the files read by the script in the build graph.
  `cargo:rerun-if-changed` cannot add a Bazel input.
- [cargo_env](./cargo_env.md) — Helper that returns Cargo's standard
  `CARGO_*` env-var dict, used by rules that need to reproduce Cargo's
  compilation environment.
- [extract_cargo_lints](./extract_cargo_lints.md) — Read the `[lints]` table
  from a `Cargo.toml` and produce a [`rust_lint_config`](./rust_lint_config.md)
  target from it, so Cargo-defined lints apply to Bazel-built crates.

## Passing paths between build scripts

With [path mapping](./path_mapping.md) enabled, two actions in one build
can see a header at different paths. Bazel maps the files it stages for
each action. It leaves the text inside an environment file unchanged.

### A header from another script

Suppose `z_build` generates `include/header.h` in the output directory
Cargo calls `OUT_DIR`. A second script, `client_build`, passes the header
to the compiler for `client`. The BUILD file connects the two scripts
through `link_deps` and gives the compiler the library that owns the header.

```starlark
load("@rules_rust//cargo:defs.bzl", "cargo_build_script")
load("@rules_rust//rust:rust_library.bzl", "rust_library")

cargo_build_script(
    name = "z_build",
    srcs = ["z_build.rs"],
    links = "z",
)

rust_library(
    name = "z",
    srcs = ["z.rs"],
    deps = [":z_build"],
)

cargo_build_script(
    name = "client_build",
    srcs = ["client_build.rs"],
    link_deps = [":z"],
)

rust_library(
    name = "client",
    srcs = ["client.rs"],
    deps = [
        ":client_build",
        ":z",
    ],
)
```

1. `z_build.rs` prints `cargo:include=` followed by the absolute path
   of its include directory. The supplied runner records which directory
   the path belongs to.
2. With `links = "z"`, `client_build.rs` receives `DEP_Z_INCLUDE`.
   The runner resolves the directory in this action's layout. The
   script joins `header.h` to that path and prints `cargo:rustc-env=Z_HEADER=`
   followed by the resulting path.
3. The compiler wrapper resolves the path again. In `client.rs`,
   `include_str!(env!("Z_HEADER"))` opens the copy staged for the compiler.
   Using `client_build`'s own `OUT_DIR` would look in the wrong directory.

The scripts print ordinary paths. Only the tools exchanging intermediate
files need to know about the [encoded form](#custom-buildinfo-producers).
For example, the first runner can write
`DEP_Z_INCLUDE=${pwd}/${out_dir}/include`. The next can write
`Z_HEADER=${pwd}/${cargo_data:2}/include/header.h`. The number refers to
the directory in the second script's list. It can change with the graph.

### Choosing how to pass a path

- Keep values in **`build_script_env_files`** portable. A generated file containing
  `MODE=release` is fine. A value such as
  `HEADERS=${pwd}/bazel-out/k8-fastbuild/bin/pkg/include` can break when the
  reader sees `bazel-out/cfg`. Expanding `${pwd}` only changes the working
  directory prefix. These files have no associated output directory.
- When replacing a build script with **`cargo_dep_env`**, use `out_dir` for the
  generated directory and `src` for the metadata file. Write
  `DEP_X_INCLUDE=${pwd}/${out_dir}/include` in `src` so each consuming script
  finds the headers in its own sandbox. When you supply `out_dir`, the
  leading `${pwd}/${out_dir}` path component is reserved even with mapping
  disabled. A bare `${out_dir}` remains literal. If a `genrule` writes the
  metadata, use `cmd = "echo 'DEP_X_INCLUDE=$${pwd}/$${out_dir}/include' > $@"`
  so the reader can resolve the directory in its own sandbox.
- Pass one generated path per **`DEP_*` value**. Use separate variables for
  `OUT_DIR/a` and `OUT_DIR/b`. In `OUT_DIR/a:OUT_DIR/b`, the runner only
  rebinds the leading path. Avoid a trailing backslash in a value.
  The existing line format can interpret it as a continuation.
- If a script encodes a path inside metadata (for example, in a hex string),
  the runner cannot rebind it. Prefer passing the path separately. Otherwise
  add `tags = ["no-rust-path-mapping"]` to the **producing** `cargo_build_script`.
  This keeps the producer and scripts reading or forwarding its metadata
  through `link_deps` on configured paths. It can also reduce cache sharing
  for Rust compilations. An absolute path into another action's sandbox
  still cannot be reused.
- Generate shared headers under the script's `OUT_DIR`. If another rule
  generates them, give the script a directory artifact in `data` and make it
  available to the reader. A generator can declare that directory with
  `ctx.actions.declare_directory`. A `filegroup` of separate generated files
  still consists of individual files. Knowing the path of `config.h` does
  not tell the runner how to resolve a sibling `other.h` that the script
  computes from it. Rebinding individual generated files is unsupported,
  even when an intermediate script only forwards the path through `DEP_*`.

The action opening a file still needs that input. If it already has the file,
adding another dependency cannot fix a stale path in the metadata.

Use the absolute directory spelling supplied to the script. Paths made
relative, rewritten through a symlink, converted to different separators
or extended with `..` to reach outside the directory may no longer match.
Passing a path through `rustc-env` cannot repair paths stored inside
[generated source](./path_mapping.md#generated-source).

For `cargo::rustc-link-search`, the runner can resolve paths such as
`native=<absolute directory>`. A single `-Lnative=<directory>` in
`cargo::rustc-flags` stays local to the crate. For `cargo::rustc-link-arg`,
including binary and cdylib variants, use a whole object path or a joined
`-L<directory>` under `OUT_DIR` or a known generated directory.
Paths embedded in linker-specific syntax such as `-Wl,...` cannot be
reliably adjusted.

For `cargo::rustc-env`, pass the absolute path to a generated directory
in `data` as the entire value. For example, use `INCLUDE_DIR=<path>` and
add `-I` in the consumer. A path embedded in `CFLAGS=-I<path>` can retain
the producer's layout.

### When a build script stays configured

Prefer `$(execpath :headers)` in `build_script_env` over constructing a path
with `$(BINDIR)` or `$(GENDIR)`. These directory variables do not identify
an artifact and keep the script on configured paths. Use `$(execpath …)`
instead of `$(rlocationpath …)`, which this attribute rejects.

Using `$(execpath …)`, `$(location …)` or their plural forms in
`build_script_env` for an individual generated `data` file keeps the script
on configured paths. Put executables used only by the script in `tools` so
they run in the execution configuration.

The [native toolchain](./rust_toolchains.md#native-toolchain-paths)
can supply `CFLAGS`, `CXXFLAGS` and `LDFLAGS`. Values supplied in
`build_script_env` append to these flags. A literal tool override,
generated path in a rustc target query, or two directories with the same
mapped path can prevent mapping. Use explicit target inputs for paths.
If `use_default_shell_env` is enabled, also check inherited `--action_env`
values. Bazel cannot fix a path hidden there.

When a script receives an individual generated file via a location, even a
downstream crate can need configured paths. The script could advertise the
file's parent as a native library search directory, directly or via `DEP_*`.
Prefer a generated directory or the script's `OUT_DIR` for native archives.

A script can also receive an individual generated file through `DEP_*`.
If the script has individual generated files and the producer exposes
build script data, the rule can keep the script configured without
examining the contents of every runfiles tree. The script can still
produce portable output. Conversely, an opt-out or an unrecognized
location can affect readers as well.

When the script is eligible under `strip`, conflicting sources for the
same ordinary path in its Cargo manifest directory fail the action.
For example, two runfiles cannot both supply a different `assets/key`.
Give them separate destinations. Exact repeats of the same input are
fine. Keep merged `MANIFEST` and `_repo_mapping` contents independent of
order. The runner performs the check even when Bazel chooses configured
paths for that action. A conflicting remote input tree can also fail
before the script starts.

### Downstream crates

Imagine `app → client → ffi` where `ffi` has a build script. If the
script's metadata needs configured paths, the compiler for `ffi` can
stay configured. Even `app` can inherit a restriction through a file
of native library search paths. Bazel chooses the action layout before
the script runs, so it cannot tell that the file will be empty.

On `cargo_build_script`, `allow_transitive_path_mapping = True` is an
optional promise by the script owner. Set it only if **both** conditions
hold in every configuration where it is enabled.

1. The script exports no native search paths or cdylib link arguments.
   The runner checks this even with mapping off. It rejects a nonempty
   search list or arguments from `rustc-link-arg-cdylib` or
   `rustc-cdylib-link-arg`.
2. Downstream crates can use the outputs in another layout, including
   when a macro later reads a file. The runner cannot check arbitrary
   code or encoded metadata.

The rule then omits those two files from the propagated provider.
Other restrictions still apply to the script, its direct compiler,
and readers of `DEP_*`. The setting does not certify the other files
as portable. Omit it if you cannot make the promise.

For example, PyO3 stub generation can map even when a Python toolchain
puts a configured directory in `PYO3_CROSS_LIB_DIR`. Keep the affected
FFI script and consumers configured where necessary. Check the actual
target, Python configuration and any overrides. A mode that exports
nothing on Linux can still need a libpython search or macOS dynamic
lookup flags in another build. Preserve those flags.

### Custom BuildInfo producers

Skip this section if you use the supplied runner and forward its
providers unchanged. If you create `BuildInfo` or `DepInfo` from
`@rules_rust//rust:rust_common.bzl`, keep the following associations.

**A script's own directory, in either layout.** For a custom flag file
use `-Lnative=${pwd}/${out_dir}/lib` and set `BuildInfo.out_dir` to that
directory artifact. Replace the old `${bazel-out/…}` spelling. Keep one
unambiguous owner for any file using the token. Plain flags need no
conversion. If you supply dependency metadata, put the same `File`
in `DepInfo.dep_env` and the owning `BuildInfo.dep_env`. Include that
owner in `DepInfo.transitive_build_infos`. The leading directory token
in owned metadata is reserved even when stripping is disabled.

**Other generated directories, under strip.** A script can emit indexed
paths even when Bazel keeps that script configured. For example, with
`directive_path_roots = (headers, libraries)` these records refer to
different directory artifacts.

```text
Z_HEADER=${pwd}/${cargo_data:0}/include/header.h
-Lnative=${pwd}/${cargo_data:1}/lib
```

The index starts at zero in the **writer's** tuple. Preserve that order
when forwarding `rustc_env`, `dep_env`, `link_search_paths`, `flags`,
`bin_link_flags` and `cdylib_link_flags`. The stock runner uses the
separate `linker_flags` file for library names. Omit the tuple for files
without indices. Treat the leading `${pwd}/${cargo_data:N}` spelling as
reserved in indexed records.

A tuple identifies possible directories. It does not declare them as
inputs. A forwarding action can carry a path it never opens. A compiler
that opens a header must receive its directory, for example through
`compile_data`. If a directory is absent, a native search for it is
skipped. A selected explicit linker argument, even a joined `-L<dir>`,
requires the matching input and fails if it is missing. A local link
that relied on an undeclared archive can fail or pick another library.

**Portability is a separate promise.** Set
`directive_paths_are_portable = True` only when all emitted environment
and flag files, including forwarded metadata, resolve correctly in either
layout. Omitting it keeps affected compilers and scripts reading matching
dependency metadata configured. The `cargo_dep_env` rule trusts the file
you provide. Check its contents yourself.

For custom tools, see [replacement wrappers and runners](./rust_toolchains.md#replacement-wrappers-and-runners).
For user-supplied `rustc_env_files`, see [pass files by label](./path_mapping.md#pass-files-by-label).

## Toolchain

- [cargo_toolchain](./cargo_toolchain.md) — Provide the `cargo` binary that
  `cargo_build_script` exposes to build scripts as `$CARGO`. Registered for
  `@rules_rust//cargo:toolchain_type`, which rules declare as
  `rust_common.cargo_toolchain_type`. The same page documents `find_cargo`, which
  falls back to the `cargo` of the `rust_toolchain` when no `cargo_toolchain` is
  registered.
