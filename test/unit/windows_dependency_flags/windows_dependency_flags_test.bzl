"""Analysis tests for the `-Ldependency` flags of actions that run on Windows."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_library")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

_PREFIX = "-Ldependency="

def _names_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)

    # The metadata action too, if there is one.
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic in ("Rustc", "RustcMetadata")]
    asserts.true(env, len(actions) > 0, "Expected a Rustc action")

    for action in actions:
        named = [arg[len(_PREFIX):] for arg in action.argv if arg.startswith(_PREFIX)]
        libraries = [f.path for f in action.inputs.to_list() if f.extension == "rlib"]
        asserts.equals(env, 2, len(libraries))
        asserts.equals(env, sorted(libraries), sorted(named))

    return analysistest.end(env)

names_inputs_test = analysistest.make(
    _names_inputs_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label(":windows_toolchain"))],
        "//command_line_option:platforms": str(Label(":windows")),
    },
)

names_inputs_pipelined_test = analysistest.make(
    _names_inputs_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [str(Label(":windows_toolchain"))],
        "//command_line_option:platforms": str(Label(":windows")),
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
)

def _define_targets():
    # The mock toolchain only matches the tested libraries, not the process wrapper it needs.
    native.constraint_setting(name = "toolchain")
    native.constraint_value(name = "mock", constraint_setting = ":toolchain")
    native.platform(
        name = "windows",
        constraint_values = [
            "@platforms//cpu:x86_64",
            "@platforms//os:windows",
            ":mock",
        ],
    )

    rust_toolchain(
        name = "windows_rust_toolchain",
        binary_ext = ".exe",
        dylib_ext = ".dll",
        exec_triple = "x86_64-pc-windows-msvc",
        linker = ":mock_linker",
        process_wrapper = "//util/process_wrapper",
        rust_doc = ":mock_rustdoc",
        rust_std = ":std_libs",
        rustc = ":mock_rustc",
        staticlib_ext = ".lib",
        stdlib_linkflags = [],
        target_triple = "x86_64-pc-windows-msvc",
    )
    native.toolchain(
        name = "windows_toolchain",
        target_compatible_with = [":mock"],
        toolchain = ":windows_rust_toolchain",
        toolchain_type = "@rules_rust//rust:toolchain",
    )
    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_linker", "mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool + ".exe", content = [], is_executable = True)

    # All in one package, so their libraries share a directory.
    for name, deps in {"a": [], "b": [":a"], "c": [":b"]}.items():
        rust_library(
            name = name,
            srcs = ["lib.rs"],
            edition = "2021",
            tags = ["manual"],
            deps = deps,
        )

def windows_dependency_flags_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """
    _define_targets()

    names_inputs_test(
        name = "names_inputs_test",
        target_under_test = ":c",
    )
    names_inputs_pipelined_test(
        name = "names_inputs_pipelined_test",
        target_under_test = ":c",
    )

    native.test_suite(
        name = name,
        tests = [
            ":names_inputs_pipelined_test",
            ":names_inputs_test",
        ],
    )
