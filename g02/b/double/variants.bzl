"""Forward the public dependency provider across a split in the target graph."""

load("@rules_rust//rust:defs.bzl", "rust_common")

def _value(_ctx):
    return []

flavor = rule(implementation = _value, build_setting = config.string(flag = True))

def _choose(_settings, attr):
    return {"//double:flavor": attr.flavor}

_variant = transition(implementation = _choose, inputs = [], outputs = ["//double:flavor"])

def _forward(ctx):
    lib = ctx.attr.label[0]
    return [lib[DefaultInfo], lib[rust_common.crate_info], lib[rust_common.dep_info]]

choose = rule(
    implementation = _forward,
    attrs = {
        "flavor": attr.string(),
        "label": attr.label(cfg = _variant),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
)
