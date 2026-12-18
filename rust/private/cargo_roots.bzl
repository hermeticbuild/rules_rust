"""Resolve Cargo directory references against one action's declared files."""

def _root_relative_parts(f):
    return tuple(f.path.removeprefix(f.root.path + "/").split("/"))

def bind_cargo_roots(args, roots, direct, inputs, outputs, env_roots = None):
    """Bind search paths to exact inputs and keep missing environment paths distinct.

    Args:
        args: Wrapper or runner arguments.
        roots: Pending directory Files mapped to action-local IDs, consumed here.
        direct: Already known inputs.
        inputs: Depset of explicit inputs and tools.
        outputs: Files created by this action.
        env_roots: Directory Files referenced by environment records, or None for all.
    """

    # An environment value can point at an optional directory. Never stage extra
    # inputs to resolve it. A scalar-only consumer must still work, and a
    # missing header must stay missing in the sandbox even when another
    # configuration of the same directory is present. A local unsandboxed
    # script can still see undeclared files on disk.
    for f in direct:
        if f in roots:
            args.add_all([f], before_each = "--cargo-root", format_each = "input:" + roots.pop(f) + ":%s", expand_directories = False)
    if not roots:
        return

    pending = roots if env_roots == None else {f: roots[f] for f in env_roots if f in roots}
    if not pending:
        # Native searches only need evidence of exact membership.
        def present(f):
            return "input:" + roots[f] + ":" + f.path if f in roots else None

        args.add_all(
            inputs,
            before_each = "--cargo-root",
            map_each = present,
            allow_closure = True,
            expand_directories = False,
        )
        return

    # Index just the unresolved directories. Compare complete components
    # below the File root to catch both ancestors and descendants. This can
    # conservatively retain a configured path across sibling repositories.
    # Only File identity proves the directory is actually available.
    same = {}
    below = {}
    missing = {}
    for root, slot in pending.items():
        parts = _root_relative_parts(root)
        same.setdefault(parts, []).append(root)
        for i in range(1, len(parts)):
            below.setdefault(parts[:i], []).append(root)
        missing[root] = "missing:" + slot + ":" + root.path

    depths = sorted({len(parts): True for parts in same})

    def overlaps(f):
        parts = _root_relative_parts(f)
        hits = [missing[r] for r in below.get(parts, [])]
        for depth in depths:
            if depth > len(parts):
                break
            for r in same.get(parts[:depth], []):
                if r != f:
                    hits.append(missing[r])
        return hits

    # Default to the reader's layout. A collision with another candidate,
    # output or input needs the configured spelling unless this exact File
    # is also staged. An implicit tool runfile is not an exec-path input.
    # A configured path can cost a cache hit even for scalar-only records.
    # Analysis knows the possible directories before the script emits values.
    for root, slot in pending.items():
        if overlaps(root):
            args.add("--cargo-root", missing[root])
        else:
            args.add_all([root], before_each = "--cargo-root", format_each = "default:" + slot + ":%s", expand_directories = False)
    for output in outputs:
        args.add_all(overlaps(output), before_each = "--cargo-root")

    def check_input(f):
        if f.is_source:
            return None
        hits = overlaps(f)
        if f in roots:
            hits.append("input:" + roots[f] + ":" + f.path)
        return hits or None

    args.add_all(
        inputs,
        before_each = "--cargo-root",
        map_each = check_input,
        allow_closure = True,
        expand_directories = False,
        uniquify = True,
    )
