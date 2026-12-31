# `rules_rust` backwards compatibility policy

This document defines the backwards compatibility policy for rules_rust and
defines the process for making compatibility breaking changes. Any exception to
this process will have to be thoroughly discussed and there will have to be a
consensus between maintainers that the exception should be granted.

## What is a compatibility breaking change?

A backwards compatible change has the property that a build that is green,
correct, is using stable APIs of `rules_rust`, and is using a supported version
of Bazel before the change is still green and correct after the change. In
practice it means that users should not have to modify their project source
files, their `BUILD` files, their `bzl` files, their `rust_toolchain`
definitions, their platform definitions, or their build settings.

A backwards compatible release has the property that it only contains backward
compatible changes.

`rules_rust` follow [SemVer 2.0.0](https://semver.org/). `rules_rust` promise
that all minor version number and patch version number releases only contain
backwards compatible changes.

`rules_rust` don't make any guarantees about compatibility between a released
version and the state of the `rules_rust` at HEAD.

Backwards incompatible changes will have to follow a process in order to be
released. Users will be given at least one release where the old behavior is
still present but deprecated to allow smooth migration of their project to the
new behavior.

### Compatibility before 1.0

All minor version number releases before version 1.0 can be backwards incompatible.
Backwards incompatible changes still have to follow the the process, but minimum
time for migration is reduced to 2 weeks.

## What Bazel versions are supported?

`rules_rust` support the current Bazel LTS at the time of a `rules_rust`
release.

Stamped compilations use Bazel's private `actions.transform_version_file`
API to keep unused values such as `BUILD_TIMESTAMP` out of compiler cache
keys. Bazel must allow the repository that provides `@rules_rust` to call
this API, even with path mapping off. When the `rules_rs` extension supplies
`@rules_rust`, this requires access for `rules_rs` at `rust/private`.

Use `{KEY}` placeholders in the effective compiler environment, including
those introduced by stable stamps. Volatile values should be single-line
literals. Nested placeholders and chains of volatile substitutions are
unsupported.

[Path mapping](docs/src/path_mapping.md#requirements) has additional
requirements on Bazel 9. Mapped, stamped builds need the workspace status
fix included in 9.4.0. Generated native toolchain paths can still require a
patched Bazel on 9.4.0. See the [migration checklist](#upgrading-rust-rules-with-path-mapping)
even if you leave mapping off.

Support for the current Bazel rolling release is on the best effort basis. If
the CI build of `rules_rust` against the current Bazel rolling release is green,
it has to stay green. If the build is already red (because the new Bazel rolling
release had incompatible changes that broke `rules_rust`), it is acceptable to
merge PRs leaving the build red as long as the reason for failure remains the
same. We hope red CI with the current rolling release will be rare.

`rules_rust` don't promise all new `rules_rust` features available to the
current Bazel rolling release to be be available to the current Bazel LTS
release (because Bazel compatibility policy doesn't allow us to make that
promise, and some new features of `rules_rust` require new Bazel features that
are only available in Bazel rolling releases). `rules_rust` will aim that new
features available to the current Bazel rolling release will be available to the
next Bazel LTS release at latest.

Whenever there is a new Bazel LTS release, all releases of `rules_rust` will maintain
support for the older LTS version for at least 3 months unless Bazel doesn't allow this.

## What host platforms are supported?

Platforms subject to backwards compatibility policy are
`x86_64-unknown-linux-gnu` and `x86_64-apple-darwin` (platforms supported by `rules_rust`).
Process for moving a best effort platform to a supported platform is consensus-based.

## Upgrading Rust rules with path mapping

Projects using the supplied tools and ordinary Rust targets can keep
their BUILD files. If you already set `--experimental_output_paths=strip`
for another language, read both lists before upgrading.

### Even with mapping off

- **Custom toolchains and launchers.** The `rust_toolchain` attribute
  `process_wrapper` still takes a label. Its resolved value is now
  `DefaultInfo.files_to_run`. Use `.executable` where you need a `File`.
  Forward the arguments to the matching tools. A generated `rustc_env`
  location can arrive via `--env-file` instead of the launcher's own
  environment. See the [wrapper and runner interfaces](docs/src/rust_toolchains.md#replacement-wrappers-and-runners).
- **Custom Cargo producers and readers.** Keep each generated file with
  its owner. Replace the old `${bazel-out/…}` flag substitution with
  `${out_dir}` and supply `BuildInfo.out_dir`. A leading
  `${pwd}/${out_dir}` in owned dependency metadata refers to the producer.
  [Forwarding the original provider](docs/src/cargo.md#custom-buildinfo-producers)
  avoids reconstructing these associations.
- **Prost.** Match the aspect and wrapper. Older wrappers cannot read
  `--dep_package_info`. See the [repository override](docs/src/path_mapping.md#using-both-rulesets)
  if you pin `rules_rust` separately from `rules_rs`. Update strategies,
  execution modifiers and dashboards matching `ProstGenProto`. Protobuf's
  `GenProto` also covers other languages. To isolate Prost, use
  `bazel aquery 'outputs(".*[.]prost_package_info$", deps(//pkg:my_rust_proto))'`.

### When enabling or already using stripping

- Check [Bazel and module requirements](docs/src/path_mapping.md#requirements).
  Review [native archive searches](docs/src/rust.md#native-library-searches-with-path-mapping)
  and [generated source](docs/src/path_mapping.md#generated-source).
  Both can select a different file without a build error.
- Move configured filenames out of env files and opaque flags. Pass
  [declared inputs by label](docs/src/path_mapping.md#pass-files-by-label).
  Keep [Cargo output files](docs/src/cargo.md#custom-buildinfo-producers)
  with their ordered directory tables. Use the supplied files instead of
  inferring sibling paths.
- Forward the [procedural macro requirements](docs/src/rust.md#procedural-macros-that-embed-generated-paths)
  in custom `DepInfo` producers. Check [where to opt out](docs/src/path_mapping.md#when-to-opt-out)
  when a file must keep its configured path.

### Optional settings

Neither setting below is needed to enable mapping. Both have consequences
even with stripping off.

- A positive [`generated_crate_variant`](docs/src/path_mapping.md#generated-crate-identity)
  changes generated crate identity. Rebuild consumers together with producers.
- [`allow_transitive_path_mapping`](docs/src/cargo.md#downstream-crates)
  on a build script rejects exported library searches and cdylib arguments.
  Audit the script in every configuration in which the attribute is true.

## What are the stable APIs of `rules_rust`?

`//**/private/...` (any `private` directory and it's contents) is not subject to the backwards
compatibility policy. All starlark symbols and targets is an implementation detail.

`//rust` is subject to the backwards compatibility policy. That means that anything directly
accessible from this file is considered stable.

`//cargo` is subject to the backwards compatibility policy.

`//crate_universe`, `//examples`, `//extensions`, `//ffi`, `//nix`, `//test`, `//tools`, `//util`
and any packages not mentioned by this document are by default not subject to the backwards
compatibility policy.

Experimental build settings are not subject to the backward compatibility
policy.

Incompatible build settings are subject to the backward compatibility policy,
meaning the behavior of the flag cannot change in a backwards incompatible way.

Experimental and incompatible flags should be added to `settings.bzl` files based on the scope
of the change.

| scope         | file to update                  |
| ------------- | ------------------------------- |
| `//rust/...`  | `//rust/settings:settings.bzl`  |
| `//cargo/...` | `//cargo/settings:settings.bzl` |

Bug fixes are not a breaking change by default. We'll use Common Sense (and we
will pull in more maintainers and the community to discuss) if we see a certain
bug fix is controversial. Incompatible changes to
`//cargo:defs.bzl` that make `cargo_build_script` more accurately
follow cargo's behavior are considered bug fixes.

## How to make a backwards incompatible change?

1. Create a GitHub issue (example:
[Split rust_library into smaller rules#591](https://github.com/bazelbuild/rules_rust/issues/591)).
2. Describe the change, motivation for the change, provide migration
instructions/tooling.
3. Add a build setting into `//rust:incompatible.bzl` that removes the old
behavior (whenever possible) or changes the current behavior (when just
removing the old behavior is not possible). Ideally, users should not need to
manually flip incompatible flags.
4. Mention the link to the GitHub issue in error messages. Do not add a
deprecation warning (warnings make the deprecation visible to every user
building a project, not only to the maintainers of the project or the rules).
5. Mention the issue in the `CHANGELOG` file.
6. Give the community 3 months from the first release mentioning the issue until
the flag flip to migrate.
