"""Tests that `*_without_process_wrapper` rules resolve the bootstrap toolchain in their own configuration."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_common", "rust_library")

# buildifier: disable=bzl-visibility
load("//rust/private:rust.bzl", "rust_binary_without_process_wrapper", "rust_library_without_process_wrapper")

def _same_configuration_test_impl(env, targets):
    bootstrap_output = targets.bootstrap_bin[rust_common.crate_info].output
    regular_output = targets.regular_lib[rust_common.crate_info].output
    env.expect.where(
        detail = "a `*_without_process_wrapper` target must not change configuration",
    ).that_str(bootstrap_output.root.path).equals(regular_output.root.path)

    rustc = [action for action in targets.bootstrap_bin.actions if action.mnemonic == "Rustc"]
    env.expect.that_int(len(rustc)).equals(1)
    env.expect.where(
        detail = "the bootstrap toolchain runs rustc through the bootstrap process wrapper",
    ).that_str(rustc[0].argv[0]).contains("bootstrap_process_wrapper")

def _same_configuration_test(name):
    util.helper_target(
        rust_library_without_process_wrapper,
        name = name + "_bootstrap_lib",
        srcs = ["lib.rs"],
        edition = "2021",
    )
    util.helper_target(
        rust_binary_without_process_wrapper,
        name = name + "_bootstrap_bin",
        srcs = ["main.rs"],
        edition = "2021",
        deps = [":" + name + "_bootstrap_lib"],
    )
    util.helper_target(
        rust_library,
        name = name + "_regular_lib",
        srcs = ["lib.rs"],
        edition = "2021",
    )
    analysis_test(
        name = name,
        impl = _same_configuration_test_impl,
        targets = {
            "bootstrap_bin": ":" + name + "_bootstrap_bin",
            "regular_lib": ":" + name + "_regular_lib",
        },
    )

def bootstrap_toolchain_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    test_suite(
        name = name,
        tests = [
            _same_configuration_test,
        ],
    )
