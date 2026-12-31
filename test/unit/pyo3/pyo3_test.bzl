"""Tests path mapping when generating PyO3 type stubs."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest")
load("//test/unit:common.bzl", "assert_argv_contains", "assert_argv_contains_prefix")

def _stub_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    [action] = [a for a in analysistest.target_actions(env) if a.mnemonic == "PyO3StubGen"]
    path = "bazel-out/cfg/bin/" + ctx.label.package + "/example"
    assert_argv_contains_prefix(env, action, "--module_path=" + path + ".")
    assert_argv_contains(env, action, "--output=" + path + ".pyi")
    return analysistest.end(env)

stub_path_mapping_test = analysistest.make(
    _stub_path_mapping_test_impl,
    config_settings = {
        "//command_line_option:experimental_output_paths": "strip",
        "//command_line_option:extra_toolchains": [
            str(Label(":toolchain")),
            "//extensions/pyo3/toolchains:toolchain",
            "@llvm//toolchain:all",
        ],
    },
)
