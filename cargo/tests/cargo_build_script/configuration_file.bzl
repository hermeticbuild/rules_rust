"""Identify a tool or data file's configuration even when its path is mapped."""

# buildifier: disable=bzl-visibility
load("//rust/private:utils.bzl", "is_exec_configuration")

def _configuration_file_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "exec" if is_exec_configuration(ctx) else "target")
    return [DefaultInfo(files = depset([out]))]

configuration_file = rule(implementation = _configuration_file_impl)
