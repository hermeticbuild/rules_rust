# Cargo

Rules for interoperating with tooling from the [Cargo][cargo] ecosystem — most
importantly, Cargo [`build.rs` scripts][build_scripts]. These rules let a Bazel
build consume the same crate-side conventions that Cargo uses (build scripts,
generated env vars, `[lints]` tables) without switching build systems.

[cargo]: https://doc.rust-lang.org/cargo/
[build_scripts]: https://doc.rust-lang.org/cargo/reference/build-scripts.html

## Rules

- [cargo_build_script](./cargo_build_script.md) — Compile and run a crate's
  `build.rs` at build time, then feed the emitted `cargo:*` directives (env vars,
  link args, rerun-if-changed inputs) into consumers of the crate.
- [cargo_env](./cargo_env.md) — Helper that returns Cargo's standard
  `CARGO_*` env-var dict, used by rules that need to reproduce Cargo's
  compilation environment.
- [extract_cargo_lints](./extract_cargo_lints.md) — Read the `[lints]` table
  from a `Cargo.toml` and produce a [`rust_lint_config`](./rust_lint_config.md)
  target from it, so Cargo-defined lints apply to Bazel-built crates.

## Passing paths between build scripts

With path mapping enabled, two actions in the same build can see the same
header at different paths. Bazel maps the files it stages for each action.
It leaves the text inside an environment file unchanged.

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
  rebinds the leading path.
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

Prefer `$(execpath :headers)` in `build_script_env` over constructing a path
with `$(BINDIR)` or `$(GENDIR)`. These directory variables do not identify
an artifact and keep the script on configured paths.

For `cargo::rustc-link-arg`, the runner can rebind a whole object path or a
joined `-L<directory>` argument under `OUT_DIR` or a known generated directory.
Paths embedded in linker-specific syntax such as `-Wl,...` cannot be rebound.

For `cargo::rustc-env`, pass the absolute path to a generated directory
in `data` as the entire value. For example, use `INCLUDE_DIR=<path>` and
add `-I` in the consumer. A path embedded in `CFLAGS=-I<path>` can retain
the producer's layout.

Using `$(execpath …)`, `$(location …)` or their plural forms in
`build_script_env` for an individual generated `data` file keeps the script
on configured paths. Put executables used only by the script in `tools` so
they run in the execution configuration.

By default the C++ toolchain supplies `CFLAGS` and `CXXFLAGS`. Toolchain
authors should mark generated execroot-relative paths in feature flags and
environment entries with `%{path:...}` and use Bazel with the
[tool, argument and environment fixes](https://github.com/bazelbuild/bazel/pull/30789).
A path hidden in an opaque flag can still point into the wrong directory
under strip.

When a script receives an individual generated file via a location, even a
downstream crate can need configured paths. The script could advertise the
file's parent as a native library search directory, directly or via `DEP_*`.
Prefer a generated directory or the script's `OUT_DIR` for native archives.

Custom `BuildInfo` producers can opt in to mapping by setting
`directive_paths_are_portable = True`. Only do so when all emitted files
resolve paths in the reader's layout, including `rustc_env`, compiler and
linker flags, search paths and dependency metadata. For instance, emit
`HEADER=${pwd}/${out_dir}/config.h` in `rustc_env` and supply the matching
`out_dir`. Omitting the field keeps Rust compiler actions that read these
files configured. Build scripts reading a matching `dep_env` also keep
configured paths, even when they only forward a `DEP_*` value.

With path mapping enabled, both source and generated `rustc_env_files` must
work in either layout. Values like `MODE=release` are safe. Bazel doesn't
rewrite paths inside files, and the writer and compiler can use different
layouts even in one build.

For a generated file that Rust reads at compile time, remove the key from
the env file and let the compiler action resolve the path instead.

```starlark
compile_data = [":asset"],
rustc_env = {"ASSET": "$(execpath :asset)"},
```

If the writer always emits configured paths, you can instead set
`tags = ["no-rust-path-mapping"]` on the consuming crate. This only works
if the writer itself never uses mapped paths.

## Toolchain

- [cargo_toolchain](./cargo_toolchain.md) — Provide the `cargo` binary that
  `cargo_build_script` exposes to build scripts as `$CARGO` and that
  [crates_vendor](./crates_vendor.md) runs. Registered for
  `@rules_rust//cargo:toolchain_type`, which rules declare as
  `rust_common.cargo_toolchain_type`. The same page documents `find_cargo`, which
  falls back to the `cargo` of the `rust_toolchain` when no `cargo_toolchain` is
  registered.
