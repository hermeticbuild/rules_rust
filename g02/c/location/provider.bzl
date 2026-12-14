"""Verify that the public provider keeps analysis-time expanded values."""

load("@rules_rust//rust:defs.bzl", "rust_common")

def _check_provider_impl(ctx):
    observed = ctx.attr.target[rust_common.crate_info].rustc_env
    expected = "${pwd}/" + ctx.file.asset.path
    if observed["ASSET"] != expected or observed["WINNER"] != expected:
        fail("CrateInfo environment changed")
    return [DefaultInfo(files = ctx.attr.target[DefaultInfo].files)]

check_provider = rule(
    implementation = _check_provider_impl,
    attrs = {
        "asset": attr.label(allow_single_file = True),
        "target": attr.label(),
    },
)
