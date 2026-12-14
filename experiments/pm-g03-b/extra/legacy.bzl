"""Old reader using BuildInfo and only the existing dollar-pwd substitution."""

load("@rules_rust//rust:rust_common.bzl", "BuildInfo")

def _read(ctx):
    info = ctx.attr.script[BuildInfo]
    output = ctx.actions.declare_file(ctx.label.name + ".txt")
    ctx.actions.run_shell(
        mnemonic = "OldReader",
        inputs = [info.dep_env, info.out_dir],
        outputs = [output],
        arguments = [info.dep_env.path, output.path],
        command = r"""
set -eu
IFS= read -r line < "$1"
path="$PWD/${line#*/}"
cat "$path" > "$2"
""",
    )
    return [DefaultInfo(files = depset([output]))]

old_reader = rule(
    implementation = _read,
    attrs = {"script": attr.label(providers = [BuildInfo])},
)
