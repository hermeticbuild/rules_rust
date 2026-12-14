"""Bindings for the Starlark implementation of rules_cc."""

load("@bazel_features//:features.bzl", "bazel_features")

def _rust_cc_compat_impl(rctx):
    # Bazel 8 cannot initialize rules_cc's private cc_info.bzl, even when
    # FDO is disabled. Choose the load before evaluating the Rust rules.
    rctx.file("BUILD.bazel", 'exports_files(["fdo.bzl"])\n')
    rctx.file("fdo.bzl", """\
load("@rules_cc//cc/private/compile:compile_build_variables.bzl", _fdo = "get_fdo_variables_and_inputs")
get_fdo_variables_and_inputs = _fdo
""" if bazel_features.cc.cc_common_is_in_rules_cc else "get_fdo_variables_and_inputs = None\n")

rust_cc_compat = repository_rule(implementation = _rust_cc_compat_impl)
