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

Stamped Rust compilations use Bazel's private `ctx.actions.transform_version_file`
API to keep unused volatile values such as `BUILD_TIMESTAMP` out of the
compiler's remote cache key. Bazel must allow the repository that supplies
`@rules_rust//rust/private` to call this API. When the `rules_rs` extension
provides `@rules_rust`, this requires access for `rules_rs` at `rust/private`,
even with path mapping off. Custom implementations of `process_wrapper` must
accept `--volatile-template` in `--resolve-stamp-env` mode.

For stamped builds with `--experimental_output_paths=strip`, use Bazel 9.4.0
or a build with the [workspace status fix](https://github.com/bazelbuild/bazel/pull/33156)
backported, such as patched 9.3.3. Otherwise Bazel can mistake the status
filename for a configuration directory and fail to stage the action inputs.

For mapped native links, even without stamping, toolchains that supply
generated paths through `cc_common` need the
[tool, argument and environment fixes](https://github.com/bazelbuild/bazel/pull/30789)
or equivalent Bazel behavior. Otherwise the linker can search
`-Lbazel-out/<config>/bin/...` while its inputs are under `bazel-out/cfg/bin`.
Bazel 9.4.0 includes the status fix but still needs these C++ changes.
Toolchain authors must mark generated path operands in feature flags and
environment variables with `%{path:...}`. Starting with `rules_cc` 0.2.19,
`cc_args(format = ...)` marks file and directory operands automatically
on Bazel versions that support path markers.

With `--experimental_output_paths=strip`, Bazel can map paths when compiling
Rust libraries and test binaries. Libraries with generated or staged crate
roots keep distinct crate identities across configurations, which can
limit cache reuse.

In `rustc_flags`, Bazel can map declared inputs referenced by
`$(execpath :target)`, `$(location :target)` and their plural forms.
For example, `@$(execpath :flags)` maps the path to a generated response
file. Bazel does not rewrite paths inside that file. If a response file
contains a configured path such as `@bazel-out/<config>/bin/inner.args`,
pass `@$(execpath :inner)` directly in `rustc_flags` instead.

In `rustc_env`, use the same location expressions to reference declared
inputs. For eligible compilations, the compiler wrapper receives values
containing generated paths through its existing `--env-file` argument,
even when mapping is off. Custom launchers that inspect their own
environment must account for these values arriving in the file.
`CrateInfo.rustc_env` keeps the configured strings.

For `rust_test(crate = ...)`, inherited `rustc_env` locations have already
been expanded by the original crate. A configured path in an inherited
value keeps the test compilation configured. The test can supply its own
location in `rustc_env` using an input it already has. Tests also respect
the wrapped crate's `no-rust-path-mapping` opt-out. A tagged linked library
or a custom forwarder missing `DepInfo.requires_configured_runtime` can
keep the test configured too. Test execution is unchanged.

Compiler actions keep their configured paths and original environment
in the following cases.

- A flag or environment location cannot be matched to a declared file.
- A Cargo build script or custom `BuildInfo` producer supplies a file without a
  [path portability guarantee](docs/src/cargo.md#passing-paths-between-build-scripts).
  User `rustc_env_files` must work in either layout and do not trigger this fallback.
- With stamping enabled, a generated path shares a variable with a
  possible stable stamp such as `{BUILD_EMBED_LABEL}` or `{STABLE_VERSION}`.
  This applies even if the status key is absent. Use separate variables
  for paths and stable stamps to keep mapping available.
- A variable containing a generated path has a newline in its name or
  value, or its value ends in a carriage return or backslash. The
  wrapper's line-based file format cannot preserve these values.

With pipelining enabled, an input can collide with only one of the library's
two outputs after path mapping. Bazel may then map only one compilation,
giving rustc different paths for the same generated or staged source. If
this causes `E0460` (for example, "found possibly newer version of crate
`leaf` which `middle` depends on"), set `disable_pipelining = True` on
the `rust_library` for `leaf`. Its dependents will use the full library
for both compilation and linking.

If Prost generates `leaf`, set `tags = ["no-rust-path-mapping"]` on the
`proto_library` that owns its source. The aspect reads tags there, so
tagging `rust_prost_library` has no effect.

With `--experimental_output_paths=strip`, protobuf decides whether to map
Prost generation. Protobuf 38.0-rc1 supports mapping this action. Older
versions such as 37.1 keep configured paths. Rust compilation can still
use mapped paths without a protobuf upgrade.

Prost generation now uses protobuf's standard `GenProto` mnemonic.
This replaces `ProstGenProto` even with mapping off.
Check strategies, execution modifiers and dashboards that match either
name, since `GenProto` covers other languages too. To find just the Prost
action, use `bazel aquery 'outputs(".*[.]prost_package_info$", deps(//pkg:my_rust_proto))'`.

If you supply `rules_rust` as a separate module, point `rules_rs` at it
so the Prost aspect and its wrapper come from the same repository.
Older wrappers cannot read `--dep_package_info` even with mapping off.
The default `use_repo` setup needs no changes.

```bzl
rules_rust_ext = use_extension("@rules_rs//rs:rules_rust.bzl", "rules_rust")
override_repo(rules_rust_ext, rules_rust = "rules_rust")
```

Path mapping does not support `$(BINDIR)` or `$(GENDIR)` in `rustc_flags` or
`rustc_env`. Use `$(execpath :target)` or `$(location :target)` to refer to
a declared input.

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
