# Opt in to source normalization

Pass `--@rules_rust//rust/settings:normalize_sources` to normalize production
`rust_library` sources in the main repository. The flag defaults to off.
Tests, Clippy, rustfmt and rustdoc still receive the original sources.
The two libraries that the normalizer itself needs, `cargo_build_script_runner`
and `global_allocator_library`, are never normalized.

`RustNormalizeSources` drops ordinary comments and keeps their line breaks.
Changing `// old` to `// a longer explanation` produces identical inputs for
`Rustc` and `RustcMetadata`. Before code on the same line, the normalizer pads
the removed text to preserve the next token's column. Changing that column
or adding a line can still trigger compilation. Rustc remaps filenames to
the original repository-relative names.

The normalizer assumes `cfg(test)` is false. It removes `#[test]` functions
and `#[cfg(test)]` functions and modules. It leaves compound predicates to
rustc and preserves doc comments, macro bodies and files that `syn` cannot
parse. Leave the flag off if macros depend on the original source text.

Declare files read by `include_str!`, `include_bytes!` or `include!` in
`compile_data` so they are available next to the normalized sources.
