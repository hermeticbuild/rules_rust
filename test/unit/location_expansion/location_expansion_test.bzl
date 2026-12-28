"""Unittest to verify location expansion in rustc flags"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_common", "rust_library", "rust_test")
load("//test/unit:common.bzl", "assert_action_mnemonic", "assert_argv_contains", "assert_env_value")

def _find_action(tut, mnemonic):
    for action in tut.actions:
        if action.mnemonic == mnemonic:
            return action
    return None

def _location_expansion_rustc_flags_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = tut.actions[1]
    assert_action_mnemonic(env, action, "Rustc")

    # The generated flags and the staged source must use the same layout.
    (source,) = [arg for arg in action.argv if arg.endswith("/test/unit/location_expansion/mylibrary.rs")]

    # All four forms must be prefixed with @${pwd}/ so that process_wrapper
    # can resolve them to absolute paths at run time. Each form references a
    # distinct generated file so every assertion targets a unique path.
    base = "@${pwd}/" + source.removesuffix("mylibrary.rs")
    assert_argv_contains(env, action, base + "flag_execpath.data")
    assert_argv_contains(env, action, base + "flag_execpaths.data")
    assert_argv_contains(env, action, base + "flag_location.data")
    assert_argv_contains(env, action, base + "flag_locations.data")
    root = base[1:]
    assert_argv_contains(env, action, '--cfg=pair="' + root + "flag_execpath.data " + root + 'flag_location.data"')
    assert_argv_contains(env, action, '--cfg=joined="' + root + "flag_location.data:" + root + 'flag_location.data/end"')
    return analysistest.end(env)

location_expansion_rustc_flags_test = analysistest.make(_location_expansion_rustc_flags_test)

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
    (source,) = [arg for arg in action.argv if arg.endswith("/test/unit/location_expansion/mylibrary_env.rs")]
    asset = "${pwd}/" + source.removesuffix("mylibrary_env.rs") + "flag_execpaths.data"
    root_source = tut[rust_common.crate_info].rustc_env["PAIR"].partition("=")[0]
    assert_argv_contains(env, action, "MY_DATA=" + asset)
    assert_argv_contains(env, action, "PAIR=" + root_source + "=" + asset)
    return analysistest.end(env)

location_expansion_rustc_env_test = analysistest.make(_location_expansion_rustc_env_test)

def _rustc_env_fallback_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")

    # One unsafe value keeps the entire compilation on its original transport.
    for key in ("MY_DATA", "OTHER"):
        asserts.equals(env, tut[rust_common.crate_info].rustc_env[key], action.env.get(key))
    return analysistest.end(env)

rustc_env_fallback_test = analysistest.make(_rustc_env_fallback_test)

def _location_expansion_build_script_env_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "CargoBuildScriptRun")
    expected = "${pwd}/" + ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    assert_env_value(env, action, "MY_DATA", expected)
    return analysistest.end(env)

location_expansion_build_script_env_test = analysistest.make(_location_expansion_build_script_env_test)

def _location_expansion_test():
    for suffix in ("execpath", "execpaths", "location", "locations"):
        write_file(
            name = "flag_generator_" + suffix,
            out = "flag_" + suffix + ".data",
            content = [
                "--cfg=test_flag",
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

    # A stable stamp in a separate variable leaves the paths eligible.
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

    # Exercise inherited and directly authored environments independently.
    rust_test(
        name = "inherited_env",
        crate = ":mylibrary_env",
        edition = "2018",
    )

    rust_test(
        name = "mytest_env",
        srcs = ["mytest_env.rs"],
        edition = "2018",
        rustc_env = {
            # Environment keys are neither wrapper flags nor Args format strings.
            "--NAME": "$(location :flag_generator_execpaths)",
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
            "P%S": "$(location :flag_generator_execpaths)",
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

    location_expansion_rustc_flags_test(
        name = "location_expansion_rustc_flags_test",
        target_under_test = ":mylibrary",
    )

    location_expansion_rustc_env_test(
        name = "location_expansion_rustc_env_test",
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
            ":inherited_env",
            ":mytest_env",
        ],
    )
