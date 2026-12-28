"""Test rules for sources and libraries built in a different configuration."""

load("@rules_rust//rust:defs.bzl", "rust_common")

_CHANGE_CFG = "//test/generated_inputs:change_cfg"

def _change_cfg_impl(settings, _attr):
    return {_CHANGE_CFG: not settings[_CHANGE_CFG]}

change_cfg_transition = transition(
    implementation = _change_cfg_impl,
    inputs = [_CHANGE_CFG],
    outputs = [_CHANGE_CFG],
)

def _input_from_different_cfg_impl(ctx):
    rs_file = ctx.actions.declare_file(ctx.label.name + ".rs")

    ctx.actions.write(
        output = rs_file,
        content = """
pub fn generated_fn() -> String {
    "Generated".to_owned()
}

#[cfg(test)]
mod tests {
    #[test]
    fn test_generated() {
        assert_eq!(super::generated_fn(), "Generated".to_owned());
    }
}
""",
    )

    return OutputGroupInfo(generated_file = depset([rs_file]))

input_from_different_cfg = rule(
    implementation = _input_from_different_cfg_impl,
    attrs = {
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
    cfg = change_cfg_transition,
)

def _library_in_different_cfg_impl(ctx):
    lib = ctx.attr.lib
    return [lib[DefaultInfo], lib[rust_common.crate_info], lib[rust_common.dep_info]]

library_in_different_cfg = rule(
    implementation = _library_in_different_cfg_impl,
    attrs = {
        "lib": attr.label(mandatory = True, providers = [rust_common.crate_info, rust_common.dep_info]),
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
    cfg = change_cfg_transition,
)
