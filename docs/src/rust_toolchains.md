# Toolchains

A Rust build in Bazel selects its compiler, standard library, and companion tools
through a set of registered [Bazel toolchains][bazel_toolchains]. `rules_rust`
ships one toolchain type per companion tool so that Rust, `rustdoc`, `clippy`,
`rustfmt`, `cargo`, and `rust-analyzer` can be resolved independently, and so
that a compile action depends only on the compiler it runs.

[bazel_toolchains]: https://bazel.build/extending/toolchains

Most users register toolchains via the `rust` module extension (see
[Bzlmod](./rust_bzlmod.md)) rather than declaring these rules directly. The rules
below exist for users who need to define custom toolchains — for example, to point
at a locally built `rustc` or to add a target triple that the extension doesn't
cover.

## Toolchain rules

- [rust_toolchain](./rust_toolchain.md) — Declare a Rust compilation toolchain: the
  `rustc` binary, standard library, linker, and per-target compilation settings.
  Only what every compile action needs lives here; the tools below have
  toolchains of their own so their binaries stay out of compile inputs.
- [rustdoc_toolchain](./rustdoc_toolchain.md) — Declare a toolchain providing the
  `rustdoc` binary used by [rust_doc](./rust_doc.md) and [rust_doc_test](./rust_doc_test.md).
  Build scripts do not see it unless a [cargo_build_script](./cargo_build_script.md)
  lists it in `toolchains` and maps `$(RUSTDOC)` in `build_script_env`. The `rust`
  module extension registers one next to every `rust_toolchain`, from the same
  distribution, since `rustdoc` must match `rustc` exactly. The `rust_doc`
  attribute of `rust_toolchain` is deprecated in its favor and is only consulted
  when no `rustdoc_toolchain` is registered.
- [clippy_toolchain](./clippy_toolchain.md) — Declare a toolchain providing the
  `clippy-driver` (and optionally `cargo-clippy`) binary used by the
  [clippy](./clippy.md) rules. Registered next to every `rust_toolchain` in the
  same way. The `clippy_driver` and `cargo_clippy` attributes of `rust_toolchain`
  are deprecated in its favor and are only consulted when no `clippy_toolchain`
  is registered.
- [rustfmt_toolchain](./rustfmt_toolchain.md) — Declare a toolchain providing the
  `rustfmt` binary used by [rustfmt](./rustfmt.md) rules.
- [rust_analyzer_toolchain](./rust_analyzer_toolchain.md) — Declare a toolchain
  providing the `rust-analyzer` binary and proc-macro server used by the
  [rust_analyzer](./rust_analyzer.md) integration.
- [cargo_toolchain](./cargo_toolchain.md) — Provide the `cargo` binary for
  [cargo_build_script](./cargo_build_script.md). The `rust` module extension
  registers the Cargo and Rust toolchains together so that `cargo` and
  `rustc` come from the same release. The build script rule checks that
  `version`, `iso_date` and `channel` match. The `cargo` attribute of
  `rust_toolchain` is deprecated in its favor and is only consulted when no
  `cargo_toolchain` is registered.

## Rule author helpers

`rust_common` carries the label of every toolchain type `rules_rust` defines:
`toolchain_type`, `rustdoc_toolchain_type`, `clippy_toolchain_type`,
`rustfmt_toolchain_type`, `rust_analyzer_toolchain_type` and
`cargo_toolchain_type`. A rule declares the ones it needs in `toolchains`, for
example `config_common.toolchain_type(rust_common.clippy_toolchain_type,
mandatory = False)`, and reads them back with `ctx.toolchains[...]`.

While the deprecated `rust_doc`, `clippy_driver`, `cargo_clippy` and `cargo`
attributes of `rust_toolchain` remain, the matching
[find_rustdoc](./rustdoc_toolchain.md#find_rustdoc),
[find_clippy](./clippy_toolchain.md#find_clippy) and
[find_cargo](./cargo_toolchain.md#find_cargo) helpers prefer the registered
toolchain and fall back to those attributes.

## Data rules

- [rust_stdlib_filegroup](./rust_stdlib_filegroup.md) — Group the files of a Rust
  standard library archive into a target that can be attached to a
  `rust_toolchain` via the `rust_std` attribute.

## Path mapping

If you use the supplied tools, start with the [requirements](./path_mapping.md#requirements).
Read this section if you configure a C++ toolchain, implement a Rust
toolchain, or replace a tool that reads Cargo output.

### Native toolchain paths

Suppose a linker flag refers to a generated library directory. Bazel can
place the directory under `bazel-out/cfg/bin` while the linker still sees
`-Lbazel-out/k8-fastbuild/bin/…`. That can fail the link or find a
different library. Three things must work together.

1. **The toolchain identifies path operands.** Mark the path within a
   C++ feature flag or environment entry using `%{path:…}`. Starting
   with `rules_cc` 0.2.19, `cc_args(format = ...)` marks file and
   directory operands automatically on Bazel versions supporting path
   markers. A preformatted path hidden in an ordinary string can still
   be wrong. Check Cargo's compiler and linker flags as well as rustc.
2. **Bazel resolves them in the action's layout.** When generated paths
   pass through `cc_common`, use a Bazel build with the behavior of
   [#30789](https://github.com/bazelbuild/bazel/pull/30789) for
   `get_tool_for_action`, `get_memory_inefficient_command_line` and
   `get_environment_variables` during argument expansion. For a backport,
   see the [three getters in CcModule.java](https://github.com/bazelbuild/bazel/blob/36f466b27f4a846c44024c6832af5dff04e64f9b/src/main/java/com/google/devtools/build/lib/rules/cpp/CcModule.java).
   The Rust rules do not require the separate optional `DirectoryExpander`
   change. The workspace status fix for stamping is independent.
3. **The rule defers the lookup.** Bazel chooses the layout after analysis.
   Keep files as `File` objects and invoke those getters when expanding
   arguments. For example, prefer `args.add("--config", ctx.file.config)`
   over passing `ctx.file.config.path`. Declare the input too.

A `map_each` callback can format an argument using the paths in that
action. For example, this produces one search flag per directory without
expanding the files inside it.

```starlark
def _native_search(directory):
    return "-Lnative=" + directory.path

def _add_searches(args, directories):
    args.add_all(
        directories,
        map_each = _native_search,
        expand_directories = False,
    )
```

When a single argument depends on several values, the rule can pass a
one-element list containing a `struct` to `add_all`. That runs the callback
once with the whole group. Read the files' paths inside the callback.
A `struct` cannot recover a path already converted to a string. For a
generated path needed in the environment, pass it through a deferred
argument or file and have the launcher set the variable.

### Process wrapper

The `rust_toolchain(process_wrapper = …)` attribute still takes a label.
If you construct the resolved `ToolchainInfo`, provide its
`process_wrapper` field as a `FilesToRunProvider` in both layouts.

```starlark
# In the toolchain implementation
wrapper = ctx.attr.process_wrapper[DefaultInfo].files_to_run

# In the consuming rule
wrapper = toolchain.process_wrapper
ctx.actions.run(
    executable = wrapper,
    arguments = [args],
    inputs = inputs,
    outputs = outputs,
)
```

Keeping the provider lets Bazel include the wrapper's runfiles. Use
`wrapper.executable` for a `File` argument, and `wrapper.executable.path`
when displaying the path. Custom toolchains passing a bare `File` and
consumers reading `wrapper.path` need to change together.

### Replacement wrappers and runners

Prefer forwarding the complete argument list to the matching supplied
tools. The following is a migration checklist for independent
implementations of their **private** interfaces. It covers the changes
that affect how the tools pass paths to one another.

**In both layouts**

- The compiler launcher must honor repeated `--env-file` arguments. A
  generated location from `rustc_env` can now arrive there. Reading
  only the launcher's own environment misses that value.
- In `--resolve-stamp-env` mode, `--volatile-template FILE` is required.
  After applying file overrides and stable stamps, write one `KEY {KEY}`
  line per distinct placeholder in key order. Read the resulting
  `--volatile-status-file` one line at a time. A trailing backslash
  belongs to the value.
- Keep `--arg-file FILE` with any `--arg-file-out-dir FILE DIR` binding.
  Resolve `${out_dir}` for each file before merging its flags.
  `--out-dir` still describes the direct script. Select records in
  `--bin-arg-file` for the matching `--cargo-bin-name` and those applying
  to every binary before resolving paths.
- The Cargo runner must install repeated `--env=NAME=VALUE` assignments
  before the first rustc target configuration query. Split each assignment
  at its first `=`. Preserve overrides, flag appends and env file order.
  Associate each `--input_dep_env_out_dir` with the preceding
  `--input_dep_env_path`.
- With [`allow_transitive_path_mapping`](./cargo.md#downstream-crates),
  the runner receives `--assert_no_transitive_link_flags=FILE` in place
  of `--link_search_paths=FILE`. Reject exported search paths and cdylib
  link arguments. On success still write the empty search file.

**When stripping is enabled**

- Use the supplied files. The execution configuration uses `.exec.out_dir`,
  `.exec.crf` and `.exec.cdyliblinkflags` to keep host and target artifacts
  distinct. Deriving an environment filename from `OUT_DIR` can point
  at a nonexistent sibling.
- The runner must honor `--require_unique_manifest_paths` and
  `--encode_directive_paths` even if its own paths remain configured.
  Decode incoming directory references whenever bindings are supplied.
- Both tools receive repeated `--cargo-file-roots FILE IDS` and
  `--cargo-root KIND:ID:PATH`. `IDS` is a comma-separated list mapping
  the [writer's directory indices](./cargo.md#custom-buildinfo-producers)
  to this action's IDs. For example, with `--cargo-file-roots z.env 4,2`
  the token `${cargo_data:0}` in `z.env` refers to ID 4.
- For environment values, prefer `input` (the actual staged directory),
  then `missing` (a configured spelling kept distinct to avoid a collision),
  then `default` (the expected layout). Only `input` makes a directory
  usable for native searches and selected linker arguments. An implicit
  tool runfile need not exist at its execution path. These fallbacks
  let a script relay a path without opening the directory. They can
  preserve a configuration in the action key even if all the final
  values are plain text.
- After stable stamping, use the binding of the last `--env-file` that
  set each key. A plain user override clears the previous Cargo binding.
  Resolve only the winning value. Keep the Cargo file association even
  if Bazel chose different layouts for the writer and reader.

If you use the private `construct_arguments` helper, call
`bind_cargo_paths` with the actual inputs, outputs and tools of **each**
action. The full compilation and early metadata can have different files,
as can tools such as rustdoc that consume the same Cargo records.
