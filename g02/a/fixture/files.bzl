def _materialize(ctx):
    f = ctx.actions.declare_file(ctx.attr.filename)
    if ctx.label.name == "generate":
        print("identity", ctx.configuration.short_id, ctx.configuration.is_tool_configuration(), f.owner, f.short_path, f.path)
    ctx.actions.write(f, ctx.attr.content)
    return [DefaultInfo(files = depset([f]))]

materialize = rule(
    implementation = _materialize,
    attrs = {"filename": attr.string(), "content": attr.string()},
)
