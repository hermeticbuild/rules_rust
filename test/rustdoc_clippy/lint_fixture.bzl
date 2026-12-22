"""Emit a lint response file like the Cargo lint configuration does."""

load("//rust/private:providers.bzl", "LintsInfo")

def _lint_fixture_impl(ctx):
    args = ctx.actions.declare_file(ctx.label.name + ".args")
    ctx.actions.write(args, "--deny=clippy::print_stdout\n")
    return [LintsInfo(
        clippy_lint_files = [args],
        clippy_lint_flags = [],
        rustc_lint_files = [],
        rustc_lint_flags = [],
        rustdoc_lint_files = [],
        rustdoc_lint_flags = [],
    )]

lint_fixture = rule(implementation = _lint_fixture_impl)
