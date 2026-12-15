"""Deferred expansion of Rust compiler flags and environment values.

Inspired by Fabian Meumertzheim's expanders.bzl, in particular
_resolve_via_native and the proposed tokens/emit API (A2) in docs/adoption.md.
https://github.com/fmeum/expanders.bzl/tree/dc7b45c6daa9e53442bce2f3b527401e51c948cb

This local implementation uses ctx.expand_location for all four exec-path
forms. As in utils.bzl, each path in a plural expansion needs its own
`${pwd}/` prefix while the whole value stays a single argument. Other
expressions still use Bazel's existing location-then-Make expansion.

Keep tokens independent of the originating rule context so inherited
rustc_env values can be emitted in the consuming action's layout. Replace
this module when expanders.bzl can preserve these semantics.
"""

visibility("private")

_LOCATION_FUNCTIONS = ("location", "locations", "execpath", "execpaths")
_DIRECTIVES = ["$(%s " % name for name in _LOCATION_FUNCTIONS]

def _has_location_expansion(values):
    """Return whether any value contains a location or execpath directive."""
    for value in values:
        for directive in _DIRECTIVES:
            if directive in value:
                return True
    return False

def _make(ctx, targets):
    """Share a lazy file lookup across values expanded against the same targets."""
    files = {}

    def tokens(value):
        return _tokens(ctx, value, targets, files)

    return struct(tokens = tokens)

def _tokens(ctx, value, targets, files):
    """Return literal strings and Files, or None if a location cannot be bound."""

    # Leave label resolution, alias handling, plural ordering and errors to
    # Bazel. Only bind paths returned by an explicit macro, never user text.
    parts = []
    chunks = value.split("$(")
    literal = chunks[0]
    for chunk in chunks[1:]:
        expr, close, rest = chunk.partition(")")
        if not close or expr.partition(" ")[0] not in _LOCATION_FUNCTIONS:
            literal += "$(" + chunk
            continue

        if not files:
            for target in targets + getattr(ctx.attr, "srcs", []) + getattr(ctx.attr, "deps", []):
                for file in target.files.to_list():
                    files[file.path] = file

                    # Bazel can spell a root source as ./file. Preserve that
                    # literal so other paths in the same value can still map.
                    if file.is_source and "/" not in file.path:
                        files["./" + file.path] = "./" + file.path
                executable = target[DefaultInfo].files_to_run.executable
                if executable:
                    files[executable.path] = executable

        expanded = ctx.expand_location("$(" + expr + ")", targets)
        paths = expanded.split(" ")

        # Leave unrecognized spellings (such as quoted paths) to the
        # caller's existing expansion and mapping fallback.
        if not all([path in files for path in paths]):
            return None
        parts.append(ctx.expand_make_variables(value, ctx.expand_location(literal, targets), {}))
        for i, path in enumerate(paths):
            parts.extend([" ${pwd}/" if i else "${pwd}/", files[path]])
        literal = rest
    parts.append(ctx.expand_make_variables(value, ctx.expand_location(literal, targets), {}))
    return parts

def _emit(args, tokens, prefix = ""):
    """Emit one argument, keeping directory artifacts intact."""
    args.add_joined([prefix] + tokens if prefix else tokens, join_with = "", expand_directories = False)

def _matches_generated_value(tokens, value):
    """Check a configured value without retaining an extra expanded string."""
    if not any([type(t) == "File" and not t.is_source for t in tokens]):
        return False
    return value == "".join([t.path if type(t) == "File" else t for t in tokens])

location_expansion = struct(
    has_location_expansion = _has_location_expansion,
    make = _make,
    emit = _emit,
    matches_generated_value = _matches_generated_value,
)
