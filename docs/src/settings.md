# Settings

Flags which control granular behavior of various Rust rules.

[Path mapping](./path_mapping.md) uses Bazel's `--experimental_output_paths`.
Leave `generated_crate_variant` at zero unless you can guarantee that
[generated crate identities](./path_mapping.md#generated-crate-identity)
are safe to share.
