"""Unittests for rust rules."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_analyzer_aspect", "rust_binary", "rust_common", "rust_library", "rust_proc_macro")
load(
    "//test/unit:common.bzl",
    "assert_action_mnemonic",
    "assert_list_contains",
    "assert_list_contains_adjacent_elements",
    "assert_list_contains_adjacent_elements_not",
)

def _transitive_link_search_paths_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    link_search_path_files = tut[rust_common.dep_info].link_search_path_files.to_list()
    link_search_path_basenames = [f.basename for f in link_search_path_files]

    # Checks that this contains the dep build script, but not the build script
    # of the dep of the proc_macro.
    asserts.equals(env, link_search_path_basenames, ["dep_build_script.linksearchpaths"])

    action = tut.actions[0]
    assert_action_mnemonic(env, action, "Rustc")
    archive = tut[DefaultInfo].files.to_list()[0]
    checked_output = archive
    if any([arg.endswith("-windows-msvc") for arg in action.argv]):
        object_files = [
            output
            for output in action.outputs.to_list()
            if output.extension in ("o", "obj")
        ]
        asserts.equals(env, 1, len(object_files))
        checked_output = object_files[0]
        assert_list_contains_adjacent_elements_not(env, action.argv, [
            "--check-output-for-working-dir",
            archive.path,
        ])

    assert_list_contains_adjacent_elements(env, action.argv, [
        "--check-output-for-working-dir",
        checked_output.path,
    ])

    return analysistest.end(env)

transitive_link_search_paths_test = analysistest.make(_transitive_link_search_paths_test_impl)

def _assert_out_dir_subst(env, argv, short_path, expected):
    suffix = "/" + short_path
    found = False
    for i in range(len(argv) - 1):
        if argv[i] != "--subst":
            continue
        subst_key, _, value = argv[i + 1].partition("=")
        if subst_key.endswith(suffix):
            found = True
            asserts.true(
                env,
                value.endswith(suffix),
                "Expected `--subst {}` to resolve to the build script's OUT_DIR, got '{}'".format(subst_key, value),
            )
    asserts.equals(env, expected, found, "Unexpected presence of `--subst ...{}=...`".format(suffix))

def _transitive_out_dir_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = [a for a in tut.actions if a.mnemonic == "Rustc"][0]
    inputs = action.inputs.to_list()
    input_basenames = [f.basename for f in inputs]
    assert_list_contains(env, input_basenames, "dep_build_script.out_dir")
    assert_list_contains(env, input_basenames, "expansion_data.out_dir")
    expect_macro_build_info = ctx.attr.expect_macro_build_info
    asserts.equals(env, ctx.attr.expect_macro_out_dir, "proc_macro_build_script.out_dir" in input_basenames)
    asserts.equals(env, expect_macro_build_info, "proc_macro_build_script.crf" in input_basenames)
    _assert_out_dir_subst(env, action.argv, ctx.label.package + "/dep_build_script.out_dir", True)
    _assert_out_dir_subst(env, action.argv, ctx.label.package + "/proc_macro_build_script.out_dir", expect_macro_build_info)

    # The aspect can visit a build script in both target and exec configurations.
    out_dirs = [f.basename for f in tut[OutputGroupInfo].rust_analyzer_src.to_list()]
    assert_list_contains(env, out_dirs, "dep_build_script.out_dir")
    assert_list_contains(env, out_dirs, "proc_macro_build_script.out_dir")

    return analysistest.end(env)

def _make_transitive_out_dir_test(exclude_proc_macro_build_infos):
    return analysistest.make(
        _transitive_out_dir_test_impl,
        attrs = {
            "expect_macro_build_info": attr.bool(default = not exclude_proc_macro_build_infos),
            "expect_macro_out_dir": attr.bool(default = not exclude_proc_macro_build_infos),
        },
        config_settings = {
            str(Label("//rust/settings:incompatible_do_not_propagate_proc_macro_build_infos")): exclude_proc_macro_build_infos,
        },
        extra_target_under_test_aspects = [rust_analyzer_aspect],
    )

transitive_out_dir_test = _make_transitive_out_dir_test(False)
filtered_transitive_out_dir_test = _make_transitive_out_dir_test(True)

def _transitive_link_search_paths_test():
    cargo_build_script(
        name = "proc_macro_build_script",
        srcs = ["proc_macro_build.rs"],
        edition = "2018",
    )

    cargo_build_script(
        name = "expansion_data",
        srcs = ["proc_macro_build.rs"],
        edition = "2018",
    )

    cargo_build_script(
        name = "dep_build_script",
        srcs = ["dep_build.rs"],
        edition = "2018",
    )

    for suffix, data in [
        ("", [":expansion_data"]),
        ("_with_explicit_out_dir", [":expansion_data", ":proc_macro_build_script"]),
    ]:
        rust_proc_macro(
            name = "proc_macro" + suffix,
            srcs = ["proc_macro.rs"],
            data = data,
            edition = "2018",
            deps = [":proc_macro_build_script"],
        )

        rust_library(
            name = "dep" + suffix,
            srcs = ["dep.rs"],
            edition = "2018",
            proc_macro_deps = [":proc_macro" + suffix],
            deps = [":dep_build_script"],
        )

        rust_binary(
            name = "bin" + suffix,
            srcs = ["bin.rs"],
            edition = "2018",
            deps = [":dep" + suffix],
        )

    transitive_link_search_paths_test(
        name = "transitive_link_search_paths_test",
        target_under_test = ":dep",
    )

    transitive_out_dir_test(
        name = "transitive_out_dir_test",
        target_under_test = ":bin",
    )

    filtered_transitive_out_dir_test(
        name = "filtered_transitive_out_dir_test",
        target_under_test = ":bin",
    )

    # Listing the build script in data restores its OUT_DIR for expansion
    # while its cargo runfiles and --subst entry remain filtered.
    filtered_transitive_out_dir_test(
        name = "explicit_proc_macro_out_dir_test",
        target_under_test = ":bin_with_explicit_out_dir",
        expect_macro_out_dir = True,
    )

def transitive_link_search_paths_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _transitive_link_search_paths_test()

    native.test_suite(
        name = name,
        tests = [
            ":transitive_link_search_paths_test",
            ":transitive_out_dir_test",
            ":filtered_transitive_out_dir_test",
            ":explicit_proc_macro_out_dir_test",
        ],
    )
