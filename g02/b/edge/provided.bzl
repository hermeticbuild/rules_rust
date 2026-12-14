"""External producer with a matching BuildInfo File and a continuation."""

load("@rules_rust//rust:rust_common.bzl", "BuildInfo")

def _impl(ctx):
    f = ctx.actions.declare_file("provided.env")
    d = ctx.actions.declare_directory("provided.out_dir")
    ctx.actions.write(f, "KEEP=foo\\\nbar\nTOKEN=${out_dir}\n")
    ctx.actions.run_shell(outputs = [d], arguments = [d.path], command = "mkdir -p $1 && touch $1/data")
    return [BuildInfo(
        dep_env = f,
        out_dir = d,
        rustc_env = None,
        linker_flags = None,
        link_search_paths = None,
        flags = None,
        build_script_data = depset(),
        compile_data = depset(),
    )]

external = rule(implementation = _impl)
