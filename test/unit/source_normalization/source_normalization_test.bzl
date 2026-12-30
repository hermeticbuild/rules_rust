"""Normalized sources replace compiler inputs, but not the crate's source provider."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//rust:defs.bzl", "rust_common")

def _source_normalization_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    crate = target[rust_common.crate_info]
    asserts.equals(env, [crate.root], crate.srcs.to_list())
    asserts.true(env, crate.root.is_source)
    actions = {action.mnemonic: action for action in target.actions}
    normalized = actions["RustNormalizeSources"].outputs.to_list()[0]
    for mnemonic in ["Rustc", "RustcMetadata"]:
        inputs = actions[mnemonic].inputs.to_list()
        asserts.true(env, normalized in inputs)
        asserts.false(env, crate.root in inputs)
    return analysistest.end(env)

source_normalization_test = analysistest.make(
    _source_normalization_test_impl,
    config_settings = {
        str(Label("//rust/settings:normalize_sources")): True,
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
)
