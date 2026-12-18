"""Write a file's configured path to a rustc environment file."""

load("@bazel_features//:features.bzl", "bazel_features")

def _arg_map_pair(value):
    key, file = value
    return "{}=${{pwd}}/{}".format(key, file.path)

def _env_file_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".rustc_env")
    content = ctx.actions.args()
    content.set_param_file_format("multiline")
    content.add_all(
        [(ctx.attr.key, ctx.file.src)],
        map_each = _arg_map_pair,
        expand_directories = False,
    )

    if bazel_features.rules.write_action_has_execution_requirements:
        ctx.actions.write(
            output = out,
            content = content,
            # execution_requirements = {"supports-path-mapping": ""},
        )
    else:
        ctx.actions.write(
            output = out,
            content = content,
        )
    return [DefaultInfo(files = depset([out]))]

env_file = rule(
    implementation = _env_file_impl,
    attrs = {
        "key": attr.string(
            doc = "Env-var name written as the LHS of the `KEY=<path>` line.",
            mandatory = True,
        ),
        "src": attr.label(
            doc = "File whose configured path becomes the value.",
            allow_single_file = True,
            mandatory = True,
        ),
    },
    doc = """\
Emit a one-line `KEY=${pwd}/<src.path>` file for `rustc_env_files`.
The writer uses configured paths. With path mapping, use `compile_data`
and `rustc_env = {"KEY": "$(execpath :src)"}` on the consuming crate
so the path matches the compiler's input.
""",
)
