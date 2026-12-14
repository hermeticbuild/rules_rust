"""Exercise the two-input case separately from the real one-file Rust actions."""

def _root(f):
    return f.root.path

def _both(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".txt")
    files = [ctx.info_file, ctx.version_file]
    args = ctx.actions.args()
    args.add(out)
    args.add_all(files)
    args.add_all(files, map_each = _root)
    ctx.actions.run_shell(
        outputs = [out],
        inputs = files,
        mnemonic = "StatusPair",
        arguments = [args],
        execution_requirements = {"supports-path-mapping": ""},
        command = """
set -eu
test -s "$2" && test -s "$3" || exit 1
printf '%s\\n' "$@" > "$1"
""",
    )
    return [DefaultInfo(files = depset([out]))]

two_status_files = rule(implementation = _both)
