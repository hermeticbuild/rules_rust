# Rust Rules

* Postsubmit [![Build status](https://badge.buildkite.com/76523cc666caab9ca91c2a08d9ac8f84af28cb25a92f387293.svg?branch=main)](https://buildkite.com/bazel/rustlang-rules-rust-postsubmit?branch=main)

## Overview

This repository provides rules for building [Rust](https://www.rust-lang.org/) projects with [Bazel](https://bazel.build/).

### Starter repo

The fastest way to try this in an empty project is to click the green "Use this template" button on https://github.com/bazel-starters/rust.

### Path mapping

When two configurations differ only in their output directories, Bazel can
reuse the same Rust compilation and Cargo build-script results. Enable path
mapping with `--experimental_output_paths=strip`. Check the
[Bazel and toolchain requirements](COMPATIBILITY.md#what-bazel-versions-are-supported)
before enabling it for stamped builds or native links.

### LLVM profile-guided optimization

On Bazel 9, Rust binaries and their `rlib` dependencies can participate in
ordinary LLVM IR profiling on Linux and macOS. Select a Clang toolchain
with native FDO support (for example, `llvm` 0.8.27). Match its LLVM major
to the one reported by `rustc -vV` because both compilers share a profiling
runtime.

Enable `--@rules_rust//rust/settings:experimental_use_cc_common_link` for
Rust binaries. Build with `-c opt --fdo_instrument=.`, run with
`LLVM_PROFILE_FILE` set to a writable path such as `/tmp/app-%m.profraw`,
and merge the raw profiles with a matching `llvm-profdata merge`. Expose the
indexed file through a `fdo_profile` target and rebuild with
`-c opt --fdo_profile=//path:profile` in place of `--fdo_instrument`.

For distributed ThinLTO, enable `--features=thin_lto` for both builds.
Rustc applies the profile before indexing. Pipelined metadata uses the same
profile flags to keep crate hashes consistent. Execution tools, proc macros
and bootstrap crates stay outside application profiling.

## Community

General discussions and announcements take place in the [GitHub Discussions](https://github.com/bazelbuild/rules_rust/discussions), but there are
additional places where community members gather to discuss `rules_rust`.

* Chat: [#rust](https://bazelbuild.slack.com/archives/CSV56UT0F) channel on Bazel Slack: [https://slack.bazel.build/](https://slack.bazel.build/)
* **Archived** Developer mailing list: [groups.google.com/g/rules_rust](https://groups.google.com/g/rules_rust)

## Documentation

<!-- TODO: Render generated docs on the github pages site again, https://bazelbuild.github.io/rules_rust/ -->

Please refer to [the full documentation](https://bazelbuild.github.io/rules_rust).
