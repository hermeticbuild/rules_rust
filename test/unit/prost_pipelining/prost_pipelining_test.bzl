"""Analysis tests for pipelined compilation of `rust_prost_library` crates."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_proto//proto:defs.bzl", "proto_library")
load("//extensions/prost:defs.bzl", "rust_prost_library", "rust_prost_toolchain")
load("//rust:defs.bzl", "rust_binary", "rust_common", "rust_library")

def _metadata_in_meta_subdir_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    crates = [dep.crate_info for dep in tut[rust_common.crate_group_info].dep_variant_infos.to_list()]
    asserts.equals(env, 1, len(crates))
    crate = crates[0]

    # rustc resolves a transitive dependency to any `lib<name>-<hash>*.rlib`
    # in a `-Ldependency` directory, so the hollow rlib must not sit next to
    # the full one. Unsandboxed actions see every file in that directory.
    asserts.true(env, crate.metadata != None, "expected pipelined metadata")
    asserts.equals(env, crate.output.dirname + "/_meta", crate.metadata.dirname)
    asserts.equals(env, crate.output.basename[:-len(".rlib")] + "_meta.rlib", crate.metadata.basename)
    return analysistest.end(env)

metadata_in_meta_subdir_test = analysistest.make(
    _metadata_in_meta_subdir_test_impl,
    config_settings = {
        str(Label("//rust/settings:pipelined_compilation")): True,
        "//command_line_option:extra_toolchains": [str(Label(":prost_toolchain"))],
    },
)

def prost_pipelining_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    rust_library(
        name = "prost_runtime",
        srcs = ["lib.rs"],
        edition = "2021",
    )

    rust_binary(
        name = "protoc_gen_prost",
        srcs = ["plugin.rs"],
        edition = "2021",
    )

    rust_prost_toolchain(
        name = "prost_toolchain_impl",
        prost_plugin = ":protoc_gen_prost",
        prost_runtime = ":prost_runtime",
        prost_types = ":prost_runtime",
        tonic_plugin_flag = "",
    )

    native.toolchain(
        name = "prost_toolchain",
        toolchain = ":prost_toolchain_impl",
        toolchain_type = "//extensions/prost:toolchain_type",
    )

    proto_library(
        name = "msg_proto",
        srcs = ["msg.proto"],
    )

    rust_prost_library(
        name = "msg_rs",
        proto = ":msg_proto",
        tags = ["manual"],
    )

    metadata_in_meta_subdir_test(
        name = "metadata_in_meta_subdir_test",
        target_under_test = ":msg_rs",
    )

    native.test_suite(
        name = name,
        tests = [":metadata_in_meta_subdir_test"],
    )
