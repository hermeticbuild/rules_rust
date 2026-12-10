# Opt in to source normalization

Set `normalize_sources = True` on a `rust_library` or pass
`--@rules_rust//rust/settings:normalize_sources` to enable it for libraries
in the main repository. An explicit `False` overrides the flag. External
repositories default to `False`.

`RustNormalizeSources` replaces ordinary comments and test-only items with
spaces before `Rustc` and `RustcMetadata`. For example, changing `// old` to
`// new` produces identical compiler inputs. Changing the length of the
comment, adding a line or reformatting code can still invalidate compilation.

The normalizer preserves byte offsets, line breaks and tabs. It leaves
non-ASCII ranges intact to preserve columns. Rustc remaps the normalized
directory to the original repository-relative filenames. Tests that use
`rust_test(crate = ...)`, Clippy, rustfmt and rustdoc use the original sources.

The normalizer assumes `cfg(test)` is false. It recognizes plain `#[test]`
functions and evaluates `cfg` and `cfg_attr` with `all`, `any` and `not`.
Unknown predicates stay for rustc to evaluate. Doc comments on retained items,
macro bodies and files that `syn` cannot parse pass through unchanged.

Declare files read with `include_str!`, `include_bytes!` or `include!` in
`compile_data`. They remain compiler inputs at their original locations and
are copied next to normalized sources. Leave normalization off if a macro
reads the original text of a source file or a custom attribute changes the
meaning of `#[test]`.
