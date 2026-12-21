"""Unittests for ambiguous native dependencies."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:native_binary.bzl", "native_test")
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//cargo:defs.bzl", "cargo_build_script")
load(
    "//rust:defs.bzl",
    "rust_binary",
    "rust_library",
    "rust_proc_macro",
    "rust_shared_library",
    "rust_static_library",
)

def _ambiguous_deps_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    rustc_action = [action for action in tut.actions if action.mnemonic == "Rustc"][0]

    # Toolchains can provide PIC objects in an ordinary .a. Preserve the
    # spelling of the selected archive, independent of its configuration.
    inputs = [f.basename for f in rustc_action.inputs.to_list()]
    extension = ".pic" if "libnative_dep.pic.a" in inputs else ""
    asserts.equals(
        env,
        ["-lstatic=native_dep-rules_rust-0" + extension, "-lstatic=native_dep-rules_rust-1" + extension],
        [arg for arg in rustc_action.argv if arg.startswith("-lstatic=native_dep-")],
    )

    return analysistest.end(env)

ambiguous_deps_test = analysistest.make(_ambiguous_deps_test_impl)

def _native_dep_configurations_transition_impl(_settings, _attr):
    return [
        {"//command_line_option:copt": ["-DNATIVE_DEP_CONFIGURATION=1"]},
        {"//command_line_option:copt": ["-DNATIVE_DEP_CONFIGURATION=2"]},
    ]

_native_dep_configurations_transition = transition(
    implementation = _native_dep_configurations_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:copt"],
)

def _native_dep_configurations_impl(ctx):
    return [cc_common.merge_cc_infos(cc_infos = [dep[CcInfo] for dep in ctx.attr.dep])]

_native_dep_configurations = rule(
    implementation = _native_dep_configurations_impl,
    attrs = {
        "dep": attr.label(cfg = _native_dep_configurations_transition),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _create_test_targets():
    # Reserve the first candidate name with a real archive.
    cc_library(
        name = "native_dep-rules_rust-0",
        srcs = ["third.c"],
    )

    rust_binary(
        name = "native/tool",
        srcs = ["link.rs"],
        edition = "2018",
        deps = [
            ":rlib_with_ambiguous_deps",
            ":native_dep-rules_rust-0",
        ],
    )

    # Exercise rust_binary's path mapping eligibility in the tested link.
    native_test(
        name = "link_ambiguous_libs_test",
        src = ":native/tool",
    )

    # Select just one archive even when cc_library builds both PIC and non-PIC.
    native.filegroup(
        name = "third_archive",
        srcs = [":native_dep-rules_rust-0"],
        output_group = "archive",
    )

    # Cargo's numbered archive is invisible to the CcInfo reservation pass.
    cargo_build_script(
        name = "numbered_archive",
        srcs = ["build.rs"],
        build_script_env = {"ARCHIVE": "$(execpath :third_archive)"},
        data = [":third_archive"],
        edition = "2018",
    )

    # Both tools share a basename. Only native/tool skips alias 0, so alias 1
    # must refer to a different archive for each tool.
    rust_binary(
        name = "cargo/tool",
        srcs = ["link.rs"],
        edition = "2018",
        deps = [
            ":numbered_archive",
            ":rlib_with_ambiguous_deps",
        ],
    )

    native_test(
        name = "link_numbered_archive_test",
        src = ":cargo/tool",
    )

    rust_library(
        name = "rlib_with_ambiguous_deps",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [
            "//test/unit/ambiguous_libs/first_dep:native_dep",
            "//test/unit/ambiguous_libs/second_dep:native_dep",
        ],
    )

    rust_binary(
        name = "binary",
        srcs = ["bin.rs"],
        edition = "2018",
        deps = [":rlib_with_ambiguous_deps"],
    )

    # The two configurations produce distinct archives with the same short_path.
    _native_dep_configurations(
        name = "native_dep_configurations",
        dep = "//test/unit/ambiguous_libs/first_dep:native_dep",
    )

    rust_binary(
        name = "binary_with_native_dep_configurations",
        srcs = ["bin.rs"],
        edition = "2018",
        deps = [":native_dep_configurations"],
    )

    rust_proc_macro(
        name = "proc_macro",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":rlib_with_ambiguous_deps"],
    )

    rust_shared_library(
        name = "shared_library",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":rlib_with_ambiguous_deps"],
    )

    rust_static_library(
        name = "static_library",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":rlib_with_ambiguous_deps"],
    )

    ambiguous_deps_test(
        name = "bin_with_ambiguous_deps_test",
        target_under_test = ":binary",
    )
    ambiguous_deps_test(
        name = "bin_with_native_dep_configurations_test",
        target_under_test = ":binary_with_native_dep_configurations",
    )
    ambiguous_deps_test(
        name = "staticlib_with_ambiguous_deps_test",
        target_under_test = ":static_library",
    )
    ambiguous_deps_test(
        name = "proc_macro_with_ambiguous_deps_test",
        target_under_test = ":proc_macro",
    )
    ambiguous_deps_test(
        name = "cdylib_with_ambiguous_deps_test",
        target_under_test = ":shared_library",
    )

def ambiguous_libs_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _create_test_targets()

    native.test_suite(
        name = name,
        tests = [
            ":bin_with_ambiguous_deps_test",
            ":bin_with_native_dep_configurations_test",
            ":staticlib_with_ambiguous_deps_test",
            ":proc_macro_with_ambiguous_deps_test",
            ":cdylib_with_ambiguous_deps_test",
            ":link_ambiguous_libs_test",
            ":link_numbered_archive_test",
        ],
    )
