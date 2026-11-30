"""Write a file path into a `rustc_env_files` entry."""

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

    ctx.actions.write(output = out, content = content)
    return [DefaultInfo(files = depset([out]))]

env_file = rule(
    implementation = _env_file_impl,
    attrs = {
        "key": attr.string(
            doc = "Env-var name written as the LHS of the `KEY=<path>` line.",
            mandatory = True,
        ),
        "src": attr.label(
            doc = "Single file whose exec path becomes the value.",
            allow_single_file = True,
            mandatory = True,
        ),
    },
    doc = """\
Emit a one-line `KEY=${pwd}/<src.path>\\n` file suitable for `rust_library`'s
`rustc_env_files` attribute. `process_wrapper` resolves the `${pwd}` prefix to
its working directory.

Pair with a matching `compile_data = [src]` on the consumer crate and use
`include_str!(env!("KEY"))` in Rust to embed the file's content at compile time.
""",
)
