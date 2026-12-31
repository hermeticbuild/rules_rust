"""Tests mapped paths in the wasm-bindgen action."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//extensions/wasm_bindgen:defs.bzl", "RustWasmBindgenInfo")
load("//test/unit:common.bzl", "assert_list_contains_adjacent_elements")

def _wasm_bindgen_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[RustWasmBindgenInfo]
    action = [a for a in analysistest.target_actions(env) if a.mnemonic == "RustWasmBindgen"][0]
    directory = "bazel-out/cfg/bin/" + info.wasm.short_path.rpartition("/")[0]
    asserts.true(env, action.argv[1].startswith("bazel-out/cfg/bin/"), action.argv[1])
    asserts.equals(env, directory + "/snippets", action.argv[2])
    assert_list_contains_adjacent_elements(env, action.argv, ["--out-dir", directory, "--out-name", "custom"])
    return analysistest.end(env)

wasm_bindgen_path_mapping_test = analysistest.make(
    _wasm_bindgen_path_mapping_test_impl,
    config_settings = {
        "//command_line_option:experimental_output_paths": "strip",
        "//command_line_option:extra_toolchains": [str(Label("//extensions/wasm_bindgen:default_wasm_bindgen_toolchain")), "@llvm//toolchain:all"],
    },
)
