def _materialize(ctx):
    f = ctx.actions.declare_file(ctx.attr.filename)
    ctx.actions.write(f, ctx.attr.content)
    return [DefaultInfo(files = depset([f]))]

materialize = rule(
    implementation = _materialize,
    attrs = {"filename": attr.string(), "content": attr.string()},
)
