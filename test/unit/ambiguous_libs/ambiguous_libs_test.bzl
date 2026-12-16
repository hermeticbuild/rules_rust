"""Unittests for ambiguous native dependencies."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(
    "//rust:defs.bzl",
    "rust_binary",
    "rust_common",
    "rust_library",
    "rust_proc_macro",
    "rust_shared_library",
    "rust_static_library",
)

def _get_crate_info(target):
    return target[rust_common.crate_info] if rust_common.crate_info in target else target[rust_common.test_crate_info].crate

def _ambiguous_deps_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    rustc_action = [action for action in tut.actions if action.mnemonic == "Rustc"][0]

    crate_type = _get_crate_info(tut).type
    prefix = "-lstatic:+verbatim=" if crate_type == "staticlib" else "-llink-arg="
    link_args = [
        arg[len(prefix):]
        for arg in rustc_action.argv
        if arg.startswith(prefix) and "/ambiguous_libs/" in arg
    ]
    asserts.equals(env, 2, len(link_args))
    asserts.true(env, any(["/first_dep/" in arg for arg in link_args]))
    asserts.true(env, any(["/second_dep/" in arg for arg in link_args]))
    asserts.equals(env, link_args[0].split("/")[-1], link_args[1].split("/")[-1])
    if crate_type == "staticlib":
        asserts.true(env, "-Lnative=." in rustc_action.argv)
    else:
        for arg in link_args:
            asserts.true(env, "-Clink-arg=" + arg in rustc_action.argv)

    for_shared_library = crate_type in ("dylib", "cdylib", "proc-macro")
    pic_suffix = _get_pic_suffix(ctx, for_shared_library)
    if pic_suffix:
        for arg in link_args:
            asserts.true(env, arg.endswith(pic_suffix + ".a"))
    for action in tut.actions:
        for output in action.outputs.to_list():
            asserts.false(env, "/_ambiguous_libs/" in output.path)

    return analysistest.end(env)

def _get_pic_suffix(ctx, for_shared_library):
    if ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    ) or ctx.target_platform_has_constraint(
        ctx.attr._macos_constraint[platform_common.ConstraintValueInfo],
    ):
        return ""
    else:
        compilation_mode = ctx.var["COMPILATION_MODE"]
        return ".pic" if compilation_mode == "opt" and for_shared_library else ""

ambiguous_deps_test = analysistest.make(
    _ambiguous_deps_test_impl,
    attrs = {
        "_macos_constraint": attr.label(default = Label("@platforms//os:macos")),
        "_windows_constraint": attr.label(default = Label("@platforms//os:windows")),
    },
)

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
        ],
    )
