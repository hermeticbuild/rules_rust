load("@rules_rust//rust:defs.bzl", "rust_common")

def _value(_ctx):
    return []

flavor = rule(implementation = _value, build_setting = config.string(flag = True))

def _choose(_settings, attr):
    return {"//diamond:flavor": attr.flavor}

_choose_variant = transition(
    implementation = _choose,
    inputs = [],
    outputs = ["//diamond:flavor"],
)

def _forward(ctx):
    lib = ctx.attr.lib[0]
    return [lib[DefaultInfo], lib[rust_common.crate_info], lib[rust_common.dep_info]]

variant = rule(
    implementation = _forward,
    attrs = {
        "flavor": attr.string(),
        "lib": attr.label(cfg = _choose_variant),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
)
