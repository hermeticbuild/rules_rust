"""Tests for location expansion in rustc flags and environment values."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_common", "rust_library", "rust_test")
load("//test/unit:common.bzl", "assert_argv_contains", "get_bin_dir_from_action")

def _find_action(tut, mnemonic):
    for action in tut.actions:
        if action.mnemonic == mnemonic:
            return action
    return None

def _location_expansion_rustc_flags_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")

    # Check that the library opts in, as well as the paths within each flag.
    bin_dir = "bazel-out/cfg/bin" if ctx.attr.strip else ctx.bin_dir.path
    directory = bin_dir + "/test/unit/location_expansion/"
    assert_argv_contains(env, action, directory + "mylibrary.rs")

    # All four forms must be prefixed with @${pwd}/ so that process_wrapper
    # can resolve them to absolute paths at run time. Each form references a
    # distinct generated file so every assertion targets a unique path.
    root = "${pwd}/" + directory
    assert_argv_contains(env, action, "@" + root + "flag_execpath.data")
    assert_argv_contains(env, action, "@" + root + "flag_execpaths.data")
    assert_argv_contains(env, action, "@" + root + "flag_location.data")
    assert_argv_contains(env, action, "@" + root + "flag_locations.data")
    assert_argv_contains(env, action, '--cfg=pair="' + root + "flag_execpath.data " + root + 'flag_location.data"')
    assert_argv_contains(env, action, '--cfg=joined="' + root + "flag_location.data:" + root + 'flag_location.data/end"')
    return analysistest.end(env)

location_expansion_rustc_flags_test = analysistest.make(
    _location_expansion_rustc_flags_test,
    attrs = {"strip": attr.bool()},
)

def _location_expansion_rustc_env_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")
    if not action:
        fail("No Rustc action found")

    # Keep the public value configured, but let each compiler bind its file.
    path = "/test/unit/location_expansion/flag_execpaths.data"
    asserts.equals(env, "${pwd}/" + ctx.bin_dir.path + path, tut[rust_common.crate_info].rustc_env["MY_DATA"])
    asserts.false(env, "MY_DATA" in action.env)
    asserts.false(env, "PAIR" in action.env)
    assert_argv_contains(env, action, "--env-file")
    bin_dir = "bazel-out/cfg/bin" if ctx.attr.strip else ctx.bin_dir.path
    asset = "${pwd}/" + bin_dir + path
    root_source = tut[rust_common.crate_info].rustc_env["PAIR"].partition("=")[0]
    assert_argv_contains(env, action, "MY_DATA=" + asset)
    assert_argv_contains(env, action, "PAIR=" + root_source + "=" + asset)
    return analysistest.end(env)

location_expansion_rustc_env_test = analysistest.make(
    _location_expansion_rustc_env_test,
    attrs = {"strip": attr.bool()},
)

def _rustc_env_fallback_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")

    # One unsafe value keeps the entire compilation on its original transport.
    assert_argv_contains(env, action, ctx.bin_dir.path + "/test/unit/location_expansion/mylibrary_env.rs")
    for key in ("MY_DATA", "OTHER"):
        asserts.equals(env, tut[rust_common.crate_info].rustc_env[key], action.env.get(key))
    return analysistest.end(env)

rustc_env_fallback_test = analysistest.make(_rustc_env_fallback_test)

def _location_expansion_build_script_env_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "CargoBuildScriptRun")
    expected = "${pwd}/" + get_bin_dir_from_action(action) + "/test/unit/location_expansion/flag_execpaths.data"
    asserts.false(env, "MY_DATA" in action.env)
    assert_argv_contains(env, action, "--env=MY_DATA=" + expected)
    return analysistest.end(env)

location_expansion_build_script_env_test = analysistest.make(_location_expansion_build_script_env_test)

def _location_expansion_test():
    for suffix in ("execpath", "execpaths", "location", "locations"):
        write_file(
            name = "flag_generator_" + suffix,
            out = "flag_" + suffix + ".data",
            content = [
                "--cfg=test_" + suffix,
                "",
            ],
            newline = "unix",
        )

    native.filegroup(
        name = "pair",
        srcs = [":flag_generator_location", ":flag_generator_execpath"],
    )

    rust_library(
        name = "mylibrary",
        srcs = ["mylibrary.rs"],
        edition = "2018",
        rustc_flags = [
            "@$(execpath :flag_generator_execpath)",
            "@$(execpaths :flag_generator_execpaths)",
            "@$(location :flag_generator_location)",
            "@$(locations :flag_generator_locations)",
            '--cfg=pair="$(execpaths :pair)"',
            '--cfg=joined="$(location :flag_generator_location):$(execpath :flag_generator_location)/end"',
        ],
        compile_data = [
            ":flag_generator_execpath",
            ":flag_generator_execpaths",
            ":flag_generator_location",
            ":flag_generator_locations",
            ":pair",
        ],
    )

    # A library whose location expansion lives ONLY in `rustc_env` (not
    # in `rustc_flags`). Exercises the path-mapping interaction with
    # rustc_env specifically.
    rust_library(
        name = "mylibrary_env",
        srcs = ["mylibrary_env.rs"],
        edition = "2018",
        stamp = 1,
        rustc_env = {
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
            "PAIR": "$(location //:version.bzl)=$(location :flag_generator_execpaths)",
            "VERSION": "{BUILD_EMBED_LABEL}",
        },
        compile_data = [
            ":flag_generator_execpaths",
            "//:version.bzl",
        ],
    )

    for case, suffix in {
        "stable": "/{STABLE_VERSION}",
        "builtin": "/{BUILD_EMBED_LABEL}",
        "newline": "\nline",
        "backslashes": "\\\\",
        "carriage_return": "\r",
    }.items():
        rust_library(
            name = "env_" + case,
            srcs = ["mylibrary_env.rs"],
            edition = "2018",
            stamp = 1,
            rustc_env = {
                "MY_DATA": "$(execpath :flag_generator_execpaths)",
                "OTHER": "$(location :flag_generator_execpaths)" + suffix,
            },
            compile_data = [":flag_generator_execpaths"],
        )
        rustc_env_fallback_test(
            name = "env_" + case + "_test",
            target_under_test = ":env_" + case,
        )

    # Same shape as `mylibrary_env` but built through `rust_test`, which
    # takes a different `crate_info.rustc_env` code path — see
    # `mytest_env.rs` for the details of why PR #4117 doesn't cover it.
    rust_test(
        name = "mytest_env",
        srcs = ["mytest_env.rs"],
        edition = "2018",
        rustc_env = {
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
        },
        compile_data = [
            ":flag_generator_execpaths",
        ],
    )

    cargo_build_script(
        name = "mybuildscript",
        srcs = ["build_script.rs"],
        edition = "2018",
        data = [":flag_generator_execpaths"],
        build_script_env = {
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
        },
    )

    native.config_setting(
        name = "strip_output_paths",
        values = {"experimental_output_paths": "strip"},
    )

    strip = select({
        ":strip_output_paths": True,
        "//conditions:default": False,
    })
    location_expansion_rustc_flags_test(
        name = "location_expansion_rustc_flags_test",
        strip = strip,
        target_under_test = ":mylibrary",
    )

    location_expansion_rustc_env_test(
        name = "location_expansion_rustc_env_test",
        strip = strip,
        target_under_test = ":mylibrary_env",
    )

    location_expansion_build_script_env_test(
        name = "location_expansion_build_script_env_test",
        target_under_test = ":mybuildscript",
    )

def location_expansion_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _location_expansion_test()

    native.test_suite(
        name = name,
        tests = [
            ":location_expansion_rustc_flags_test",
            ":location_expansion_rustc_env_test",
            ":env_stable_test",
            ":env_builtin_test",
            ":env_newline_test",
            ":env_backslashes_test",
            ":env_carriage_return_test",
            ":location_expansion_build_script_env_test",
        ],
    )
