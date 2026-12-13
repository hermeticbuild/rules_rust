"""Tests that every rustc action gets a private `--out-dir`.

rustc names its temporaries (`*.rcgu.o` and friends) after the crate and writes
them into `--out-dir`. Two crates with the same name in one package, such as two
`rust_binary` targets with the same `crate_name`, would otherwise share those
files and race when actions run unsandboxed (e.g. Windows or
--spawn_strategy=standalone).
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//rust:defs.bzl", "rust_binary", "rust_library")

def _out_dir(env, action):
    out_dirs = [arg[len("--out-dir="):] for arg in action.argv if arg.startswith("--out-dir=")]
    asserts.equals(env, 1, len(out_dirs), "expected one --out-dir, got " + str(out_dirs))
    return out_dirs[0] if out_dirs else None

def _private_out_dir_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = [act for act in tut.actions if act.mnemonic == "Rustc"][0]
    linked = [out for out in action.outputs.to_list() if "--emit=link=" + out.path in action.argv]
    asserts.equals(env, 1, len(linked), "expected --emit=link=<declared output>, got " + str(action.argv))
    if linked:
        asserts.equals(env, linked[0].dirname + "/_rustc/" + linked[0].basename, _out_dir(env, action))
    return analysistest.end(env)

private_out_dir_test = analysistest.make(_private_out_dir_test_impl)

def _distinct_out_dirs_test_impl(ctx):
    env = analysistest.begin(ctx)
    out_dirs = [
        _out_dir(env, [act for act in dep.actions if act.mnemonic == "Rustc"][0])
        for dep in ctx.attr.deps
    ]
    asserts.equals(env, len(out_dirs), len({out_dir: None for out_dir in out_dirs}), "rustc actions share an --out-dir: " + str(out_dirs))
    return analysistest.end(env)

distinct_out_dirs_test = analysistest.make(
    _distinct_out_dirs_test_impl,
    attrs = {"deps": attr.label_list()},
)

def private_out_dir_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    rust_binary(
        name = "same_name_bin_a",
        srcs = ["main.rs"],
        crate_name = "same_name",
        edition = "2021",
    )

    rust_binary(
        name = "same_name_bin_b",
        srcs = ["main.rs"],
        crate_name = "same_name",
        edition = "2021",
    )

    rust_library(
        name = "same_name_lib",
        srcs = ["lib.rs"],
        crate_name = "same_name",
        edition = "2021",
    )

    private_out_dir_test(
        name = "bin_private_out_dir_test",
        target_under_test = ":same_name_bin_a",
    )

    private_out_dir_test(
        name = "lib_private_out_dir_test",
        target_under_test = ":same_name_lib",
    )

    distinct_out_dirs_test(
        name = "same_crate_name_distinct_out_dirs_test",
        target_under_test = ":same_name_bin_a",
        deps = [
            ":same_name_bin_a",
            ":same_name_bin_b",
            ":same_name_lib",
        ],
    )

    native.test_suite(
        name = name,
        tests = [
            ":bin_private_out_dir_test",
            ":lib_private_out_dir_test",
            ":same_crate_name_distinct_out_dirs_test",
        ],
    )
