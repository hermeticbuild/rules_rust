"""Test rules for sources and libraries built in a different configuration."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_rust//rust:defs.bzl", "rust_common")
load("//test/unit:common.bzl", "assert_argv_contains")

_CHANGE_CFG = "//test/generated_inputs:change_cfg"
_VARIANT = str(Label("//rust/settings:generated_crate_variant"))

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

def _library_cfg_impl(settings, attr):
    return {_CHANGE_CFG: not settings[_CHANGE_CFG], _VARIANT: attr.variant}

_library_cfg = transition(
    implementation = _library_cfg_impl,
    inputs = [_CHANGE_CFG],
    outputs = [_CHANGE_CFG, _VARIANT],
)

library_in_different_cfg = rule(
    implementation = _library_in_different_cfg_impl,
    attrs = {
        "lib": attr.label(mandatory = True, providers = [rust_common.crate_info, rust_common.dep_info]),
        "variant": attr.int(),
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
    cfg = _library_cfg,
)

def _generated_identity_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    crate = target[rust_common.crate_info]
    identity = "%s_g1" % abs(hash(crate.root.short_path) + hash(repr(target.label)))
    asserts.equals(env, "libcounter-%s.rlib" % identity, crate.output.basename)
    for mnemonic in ("Rustc", "RustcMetadata"):
        action = [a for a in target.actions if a.mnemonic == mnemonic][0]
        assert_argv_contains(env, action, "--codegen=metadata=-" + identity)
        assert_argv_contains(env, action, "--codegen=extra-filename=-" + identity)
    return analysistest.end(env)

generated_identity_test = analysistest.make(
    _generated_identity_test_impl,
    config_settings = {
        _VARIANT: 1,
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
)
