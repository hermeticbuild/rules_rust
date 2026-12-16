"""Fixtures and action checks for full-path Rust native archives."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

def _archive_file_impl(ctx):
    target = ctx.attr.dep
    for linker_input in target[CcInfo].linking_context.linker_inputs.to_list():
        if linker_input.owner == target.label:
            for library in linker_input.libraries:
                archive = library.pic_static_library or library.static_library
                if archive:
                    return [DefaultInfo(files = depset([archive]))]
    fail("{} did not publish its own static archive".format(target.label))

archive_file = rule(
    implementation = _archive_file_impl,
    attrs = {"dep": attr.label(mandatory = True, providers = [CcInfo])},
)

def _rust_stdlib_linkflags_impl(ctx):
    return [ctx.toolchains[Label("@rules_rust//rust:toolchain_type")].stdlib_linkflags]

# Keep system libraries when testing an archive without its transitive CcInfo.
rust_stdlib_linkflags = rule(
    implementation = _rust_stdlib_linkflags_impl,
    toolchains = ["@rules_rust//rust:toolchain_type"],
)

def _native_link_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    rustc = [action for action in target.actions if action.mnemonic == "Rustc"][0]
    prefix = "-lstatic:+verbatim=" if ctx.attr.archive else "-llink-arg="
    paths = [arg[len(prefix):] for arg in rustc.argv if arg.startswith(prefix)]

    final_counts = {"/first/": 2, "/second/": 1, "/oddarchive.a": 0}
    for part, final_count in final_counts.items():
        matching = [path for path in paths if part in path]
        expected_count = 1 if ctx.attr.archive else final_count
        asserts.equals(env, expected_count, len(matching), "unexpected archive path count for " + part)
        if not ctx.attr.archive and matching:
            asserts.equals(env, expected_count, len([arg for arg in rustc.argv if arg == "-Clink-arg=" + matching[0]]))

    for suffix in ("native_link_paths", "native_link_paths/first", "native_link_paths/second"):
        matching = [arg for arg in rustc.argv if arg.startswith("-Lnative=") and arg.endswith(suffix)]
        asserts.equals(env, 1, len(matching), "unexpected native search path count for " + suffix)

    if ctx.attr.archive:
        asserts.true(env, "-Lnative=." in rustc.argv)
        for part in ("always_native", "/oddarchive.a"):
            asserts.true(env, any([
                arg.startswith(prefix) and part in arg
                for arg in rustc.argv
            ]))
    else:
        asserts.equals(env, 1, len([arg for arg in rustc.argv if arg.startswith("-Clink-arg=") and arg.endswith("/oddarchive.a")]))

    asserts.true(env, "-Zunstable-options" in rustc.argv)
    for action in target.actions:
        for output in action.outputs.to_list():
            asserts.false(env, "/_ambiguous_libs/" in output.path)

    return analysistest.end(env)

native_link_action_test = analysistest.make(
    _native_link_action_test_impl,
    attrs = {"archive": attr.bool()},
)
