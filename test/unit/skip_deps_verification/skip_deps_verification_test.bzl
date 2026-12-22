"""Unit tests for skip_deps_verification in //rust:defs.bzl macros."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load(
    "//rust:defs.bzl",
    "rust_library",
    "rust_proc_macro",
    "rust_static_library",
    "rust_test_suite",
)

_DepsAttrsInfo = provider(
    doc = "Records raw deps and proc_macro_deps labels on a rule target.",
    fields = {
        "deps": "List of Label objects in ctx.rule.attr.deps",
        "proc_macro_deps": "List of Label objects in ctx.rule.attr.proc_macro_deps",
        "skip_deps_verification": "Bool value of ctx.rule.attr.skip_deps_verification",
    },
)

def _inspect_deps_aspect_impl(_target, ctx):
    return [
        _DepsAttrsInfo(
            deps = [dep.label for dep in ctx.rule.attr.deps],
            proc_macro_deps = [dep.label for dep in ctx.rule.attr.proc_macro_deps],
            skip_deps_verification = getattr(ctx.rule.attr, "skip_deps_verification", False),
        ),
    ]

_inspect_deps_aspect = aspect(implementation = _inspect_deps_aspect_impl)

def _deps_attrs_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_DepsAttrsInfo]
    asserts.equals(env, [d.label for d in ctx.attr.expected_deps], info.deps)
    asserts.equals(env, [d.label for d in ctx.attr.expected_proc_macro_deps], info.proc_macro_deps)
    asserts.equals(env, ctx.attr.expected_skip_deps_verification, info.skip_deps_verification)
    return analysistest.end(env)

_deps_attrs_test = analysistest.make(
    _deps_attrs_test_impl,
    extra_target_under_test_aspects = [_inspect_deps_aspect],
    attrs = {
        "expected_deps": attr.label_list(),
        "expected_proc_macro_deps": attr.label_list(),
        "expected_skip_deps_verification": attr.bool(),
    },
)

def skip_deps_verification_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the test suite.
    """
    rust_library(
        name = "dep",
        srcs = ["dep.rs"],
        edition = "2021",
        tags = ["manual"],
    )
    rust_proc_macro(
        name = "my_macro",
        srcs = ["proc_macro.rs"],
        edition = "2021",
        tags = ["manual"],
    )

    # _symbolic_rule_wrapper (rust_library)
    rust_library(
        name = "lib_default",
        srcs = ["lib.rs"],
        edition = "2021",
        deps = [":dep"],
        proc_macro_deps = [":my_macro"],
        tags = ["manual"],
    )
    rust_library(
        name = "lib_skip",
        srcs = ["lib.rs"],
        edition = "2021",
        skip_deps_verification = True,
        deps = select({"//conditions:default": [":dep"]}),
        proc_macro_deps = select({"//conditions:default": [":my_macro"]}),
        tags = ["manual"],
    )

    # _rule_wrapper (rust_static_library)
    rust_static_library(
        name = "staticlib_default",
        srcs = ["lib.rs"],
        edition = "2021",
        deps = [":dep"],
        proc_macro_deps = [":my_macro"],
        tags = ["manual"],
    )
    rust_static_library(
        name = "staticlib_skip",
        srcs = ["lib.rs"],
        edition = "2021",
        skip_deps_verification = True,
        deps = [":dep"],
        proc_macro_deps = [":my_macro"],
        tags = ["manual"],
    )

    # rust_test_suite
    rust_test_suite(
        name = "suite_skip",
        srcs = ["suite_test.rs"],
        edition = "2021",
        skip_deps_verification = True,
        deps = [":dep"],
        proc_macro_deps = [":my_macro"],
        tags = ["manual"],
    )

    cases = [
        ("lib_default_merges_deps_test", ":lib_default", [":dep", ":my_macro"], [":dep", ":my_macro"], False),
        ("lib_skip_preserves_deps_test", ":lib_skip", [":dep"], [":my_macro"], True),
        ("staticlib_default_merges_deps_test", ":staticlib_default", [":dep", ":my_macro"], [":dep", ":my_macro"], False),
        ("staticlib_skip_preserves_deps_test", ":staticlib_skip", [":dep"], [":my_macro"], True),
        ("suite_skip_preserves_deps_test", ":suite_skip_suite_test_test", [":dep"], [":my_macro"], True),
    ]
    for test_name, target, expected_deps, expected_pm_deps, expected_skip in cases:
        _deps_attrs_test(
            name = test_name,
            target_under_test = target,
            expected_deps = expected_deps,
            expected_proc_macro_deps = expected_pm_deps,
            expected_skip_deps_verification = expected_skip,
        )

    native.test_suite(
        name = name,
        tests = [":" + c[0] for c in cases],
    )
