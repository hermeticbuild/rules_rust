"""Analysis tests for pipelined compilation of MSVC libraries with a build script."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//rust:defs.bzl", "rust_library")
load("//rust:rust_common.bzl", "BuildInfo")
load("//rust:toolchain.bzl", "rust_stdlib_filegroup", "rust_toolchain")

def _fake_build_script_impl(ctx):
    out_dir = ctx.actions.declare_directory(ctx.label.name + ".out_dir")
    ctx.actions.run_shell(outputs = [out_dir], command = "mkdir -p " + out_dir.path)
    empty = ctx.actions.declare_file(ctx.label.name + ".empty")
    ctx.actions.write(empty, "")
    return [BuildInfo(
        out_dir = out_dir,
        rustc_env = empty,
        dep_env = empty,
        flags = empty,
        linker_flags = empty,
        link_search_paths = empty,
        build_script_data = depset(),
        compile_data = depset(),
    )]

_fake_build_script = rule(
    implementation = _fake_build_script_impl,
    doc = "Stands in for a cargo_build_script that writes an OUT_DIR.",
)

def _emitted_kinds(action):
    kinds = []
    for arg in action.argv:
        if arg.startswith("--emit="):
            kinds.extend([kind.split("=")[0] for kind in arg[len("--emit="):].split(",")])
    return sorted(kinds)

def _metadata_emits_full_kinds_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    rustc = [a for a in actions if a.mnemonic == "Rustc"]
    metadata = [a for a in actions if a.mnemonic == "RustcMetadata"]
    asserts.equals(env, 1, len(rustc))
    asserts.equals(env, 1, len(metadata))
    if rustc and metadata:
        full_kinds = _emitted_kinds(rustc[0])

        # An MSVC library with a build script OUT_DIR emits an object file.
        asserts.true(env, "obj" in full_kinds, "Expected --emit=obj in {}".format(rustc[0].argv))

        # The output types reach the crate SVH, so they must match.
        asserts.equals(env, full_kinds, _emitted_kinds(metadata[0]))
    return analysistest.end(env)

metadata_emits_full_kinds_test = analysistest.make(
    _metadata_emits_full_kinds_test_impl,
    config_settings = {
        str(Label("//rust/settings:pipelined_compilation")): True,
        "//command_line_option:extra_toolchains": [str(Label(":windows_msvc_toolchain"))],
        "//command_line_option:platforms": str(Label(":windows_msvc")),
    },
)

def _define_targets():
    native.constraint_setting(name = "abi")
    native.constraint_value(name = "msvc", constraint_setting = ":abi")
    native.platform(
        name = "windows_msvc",
        constraint_values = [
            "@platforms//cpu:x86_64",
            "@platforms//os:windows",
            ":msvc",
        ],
    )

    rust_toolchain(
        name = "windows_msvc_rust_toolchain",
        binary_ext = ".exe",
        dylib_ext = ".dll",
        exec_triple = "x86_64-unknown-linux-gnu",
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
        name = "windows_msvc_toolchain",
        target_compatible_with = [":msvc"],
        toolchain = ":windows_msvc_rust_toolchain",
        toolchain_type = "@rules_rust//rust:toolchain",
    )
    rust_stdlib_filegroup(name = "std_libs", srcs = [])
    for tool in ["mock_linker", "mock_rustc", "mock_rustdoc"]:
        write_file(name = tool, out = tool + ".exe", content = [], is_executable = True)

    _fake_build_script(name = "build_script", tags = ["manual"])
    rust_library(
        name = "lib",
        srcs = ["lib.rs"],
        edition = "2021",
        deps = [":build_script"],
        tags = ["manual"],
    )

def pipelined_compilation_msvc_test_suite(name):
    """Entry-point macro for pipelined compilation tests on an MSVC target.

    Args:
        name: test suite name
    """
    _define_targets()

    metadata_emits_full_kinds_test(
        name = "metadata_emits_full_kinds_test",
        target_under_test = ":lib",
    )

    native.test_suite(name = name, tests = [":metadata_emits_full_kinds_test"])
