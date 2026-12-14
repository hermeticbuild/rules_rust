"""Analysis test for `rust_prost_library` without a `rustfmt_toolchain`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_rust//rust:defs.bzl", "rust_common")

def _prost_without_rustfmt_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    crates = [dep.crate_info for dep in target[rust_common.crate_group_info].dep_variant_infos.to_list()]
    asserts.equals(env, ["greeting_proto"], [crate.name for crate in crates])
    return analysistest.end(env)

prost_without_rustfmt_test = analysistest.make(_prost_without_rustfmt_test_impl)
