"""Unit tests verifying staticlib actions do not require or attach external C++ linkers."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:cc_toolchain_config_lib.bzl", "action_config", "feature", "tool")
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")
load(
    "//rust:defs.bzl",
    "rust_binary",
    "rust_shared_library",
    "rust_static_library",
    "rust_stdlib_filegroup",
)
load("//rust:toolchain.bzl", "rust_toolchain")
load(
    "//test/unit:common.bzl",
    "assert_action_mnemonic",
    "assert_argv_contains",
    "assert_argv_contains_prefix",
    "assert_argv_contains_prefix_not",
)

def _test_cc_config_impl(ctx):
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "staticlib-linker-test-cc-toolchain",
        host_system_name = "unknown",
        target_system_name = "unknown",
        target_cpu = "unknown",
        target_libc = "unknown",
        compiler = "unknown",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        action_configs = [
            action_config(
                action_name = ACTION_NAMES.cpp_link_dynamic_library,
                tools = [tool(path = "/usr/bin/false")],
            ),
            action_config(
                action_name = ACTION_NAMES.cpp_link_static_library,
                tools = [tool(path = "/usr/bin/false")],
            ),
        ],
        features = [
            feature(name = "static_link_cpp_runtimes", enabled = True),
        ],
    )

_test_cc_config = rule(
    implementation = _test_cc_config_impl,
    provides = [CcToolchainConfigInfo],
)

def _with_extra_toolchain_transition_impl(_settings, attr):
    return {"//command_line_option:extra_toolchains": [attr.extra_toolchain]}

_with_extra_toolchain_transition = transition(
    implementation = _with_extra_toolchain_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:extra_toolchains"],
)

_DepActionsInfo = provider(
    doc = "Forwards actions from a transitioned target without building its outputs.",
    fields = {"actions": "List[Action]"},
)

def _with_extra_toolchain_impl(ctx):
    return [
        _DepActionsInfo(actions = ctx.attr.target[0].actions),
        coverage_common.instrumented_files_info(ctx, dependency_attributes = []),
    ]

_with_extra_toolchain = rule(
    implementation = _with_extra_toolchain_impl,
    attrs = {
        "extra_toolchain": attr.label(),
        "target": attr.label(cfg = _with_extra_toolchain_transition),
    },
)

def _linker_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = [a for a in tut[_DepActionsInfo].actions if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(actions))
    action = actions[0]
    inputs = action.inputs.to_list()

    for expected in ctx.attr.expected_inputs:
        asserts.true(
            env,
            any([f.basename == expected for f in inputs]),
            "Expected '{}' in action inputs, got: {}".format(expected, inputs),
        )

    for unexpected in ctx.attr.unexpected_inputs:
        asserts.false(
            env,
            any([f.basename == unexpected for f in inputs]),
            "Did not expect '{}' in action inputs, got: {}".format(unexpected, inputs),
        )

    if ctx.attr.expect_linker_flag:
        assert_argv_contains_prefix(env, action, "--codegen=linker=")
    else:
        assert_argv_contains_prefix_not(env, action, "--codegen=linker=")
        assert_argv_contains_prefix_not(env, action, "--codegen=link-arg=")

    return analysistest.end(env)

_linker_inputs_test = analysistest.make(
    _linker_inputs_test_impl,
    attrs = {
        "expect_linker_flag": attr.bool(),
        "expected_inputs": attr.string_list(),
        "unexpected_inputs": attr.string_list(),
    },
)

def _no_linker_staticlib_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = [a for a in tut.actions if a.mnemonic == "Rustc"]
    asserts.equals(env, 1, len(actions))
    action = actions[0]
    assert_action_mnemonic(env, action, "Rustc")
    assert_argv_contains(env, action, "--crate-type=staticlib")
    assert_argv_contains_prefix_not(env, action, "--codegen=linker=")
    assert_argv_contains_prefix_not(env, action, "--codegen=link-arg=")
    return analysistest.end(env)

_no_linker_staticlib_test = analysistest.make(
    _no_linker_staticlib_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label(":no_linker_rust_toolchain_reg"))],
        "//command_line_option:platforms": str(Label(":no_cc_toolchain_platform")),
    },
)

def _no_linker_binary_error_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "No linker available for rustc")
    return analysistest.end(env)

_no_linker_binary_error_test = analysistest.make(
    _no_linker_binary_error_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label(":no_linker_rust_toolchain_reg"))],
        "//command_line_option:platforms": str(Label(":no_cc_toolchain_platform")),
    },
)

def staticlib_linker_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the test suite.
    """
    write_file(
        name = "gen_dummy_linker_tool",
        out = "dummy_linker_tool",
        content = [],
        is_executable = True,
    )
    write_file(
        name = "gen_dummy_static_runtime",
        out = "libdummy_runtime.a",
        content = [],
    )
    write_file(
        name = "gen_dummy_dynamic_runtime",
        out = "libdummy_runtime.so",
        content = [],
    )
    native.filegroup(
        name = "empty",
        srcs = [],
    )

    _test_cc_config(
        name = "test_cc_toolchain_config",
    )
    cc_toolchain(
        name = "test_cc_toolchain_impl",
        all_files = ":empty",
        compiler_files = ":empty",
        dwp_files = ":empty",
        linker_files = ":dummy_linker_tool",
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = 0,
        toolchain_config = ":test_cc_toolchain_config",
        toolchain_identifier = "staticlib-linker-test-cc-toolchain",
        static_runtime_lib = ":libdummy_runtime.a",
        dynamic_runtime_lib = ":libdummy_runtime.so",
    )
    native.toolchain(
        name = "test_cc_toolchain",
        toolchain = ":test_cc_toolchain_impl",
        toolchain_type = "@rules_cc//cc:toolchain_type",
    )

    rust_static_library(
        name = "staticlib_with_cc",
        srcs = ["lib.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
    )
    _with_extra_toolchain(
        name = "staticlib_with_cc_subject",
        extra_toolchain = ":test_cc_toolchain",
        target = ":staticlib_with_cc",
        tags = ["manual"],
    )

    rust_shared_library(
        name = "cdylib_with_cc",
        srcs = ["lib.rs"],
        edition = "2021",
        tags = ["manual", "nobuild"],
    )
    _with_extra_toolchain(
        name = "cdylib_with_cc_subject",
        extra_toolchain = ":test_cc_toolchain",
        target = ":cdylib_with_cc",
        tags = ["manual"],
    )

    # Platform with no C++ toolchain and a Rust toolchain with no linker.
    native.constraint_setting(
        name = "no_cc_os",
    )
    native.constraint_value(
        name = "no_cc_os_value",
        constraint_setting = ":no_cc_os",
    )
    native.platform(
        name = "no_cc_toolchain_platform",
        constraint_values = [":no_cc_os_value"],
    )
    write_file(
        name = "gen_mock_tool",
        out = "mock_tool",
        content = [],
        is_executable = True,
    )
    rust_stdlib_filegroup(
        name = "mock_std_libs",
        srcs = [],
    )
    rust_toolchain(
        name = "no_linker_rust_toolchain",
        allocator_library = "//rust/private/cc:empty",
        binary_ext = "",
        dylib_ext = ".so",
        exec_triple = "x86_64-unknown-linux-gnu",
        process_wrapper = "//util/process_wrapper",
        rust_doc = ":mock_tool",
        rust_std = ":mock_std_libs",
        rustc = ":mock_tool",
        staticlib_ext = ".a",
        stdlib_linkflags = [],
        target_triple = "x86_64-unknown-none",
    )
    native.toolchain(
        name = "no_linker_rust_toolchain_reg",
        target_compatible_with = [":no_cc_os_value"],
        toolchain = ":no_linker_rust_toolchain",
        toolchain_type = "//rust:toolchain_type",
    )

    rust_static_library(
        name = "staticlib_no_linker",
        srcs = ["lib.rs"],
        edition = "2021",
        target_compatible_with = [":no_cc_os_value"],
        tags = ["manual", "nobuild"],
    )
    rust_binary(
        name = "binary_no_linker",
        srcs = ["main.rs"],
        edition = "2021",
        target_compatible_with = [":no_cc_os_value"],
        tags = ["manual", "nobuild"],
    )

    _linker_inputs_test(
        name = "staticlib_excludes_cc_linker_files_test",
        target_under_test = ":staticlib_with_cc_subject",
        expected_inputs = ["libdummy_runtime.a"],
        unexpected_inputs = ["dummy_linker_tool"],
        expect_linker_flag = False,
    )
    _linker_inputs_test(
        name = "cdylib_includes_cc_linker_files_test",
        target_under_test = ":cdylib_with_cc_subject",
        expected_inputs = ["dummy_linker_tool", "libdummy_runtime.so"],
        expect_linker_flag = True,
    )
    _no_linker_staticlib_test(
        name = "staticlib_without_cc_toolchain_or_rust_linker_test",
        target_under_test = ":staticlib_no_linker",
    )
    _no_linker_binary_error_test(
        name = "binary_without_cc_toolchain_or_rust_linker_fails_test",
        target_under_test = ":binary_no_linker",
    )

    native.test_suite(
        name = name,
        tests = [
            ":binary_without_cc_toolchain_or_rust_linker_fails_test",
            ":cdylib_includes_cc_linker_files_test",
            ":staticlib_excludes_cc_linker_files_test",
            ":staticlib_without_cc_toolchain_or_rust_linker_test",
        ],
    )
