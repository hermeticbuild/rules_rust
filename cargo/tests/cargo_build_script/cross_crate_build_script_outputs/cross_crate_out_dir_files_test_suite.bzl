"""Unit tests for transitive OUT_DIR interactions."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load(
    "//test/unit:common.bzl",
    "assert_action_mnemonic",
)

def _transitive_out_dir_subst_test_impl(ctx):
    """Only the transitive search path file needs a separate OUT_DIR."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    action = tut.actions[0]
    assert_action_mnemonic(env, action, "Rustc")

    argv = action.argv
    inputs = {f.basename: f.path for f in action.inputs.to_list()}
    asserts.equals(env, inputs["bin_link_build_script.out_dir"], argv[argv.index("--out-dir") + 1])
    bindings = [argv[i + 1:i + 3] for i, arg in enumerate(argv) if arg == "--arg-file-out-dir"]
    asserts.equals(env, [[inputs["lib_build_script.linksearchpaths"], inputs["lib_build_script.out_dir"]]], bindings)
    for i, arg in enumerate(argv):
        if arg == "--subst":
            asserts.false(env, ".out_dir=" in argv[i + 1], "unexpected configured substitution key: " + argv[i + 1])

    return analysistest.end(env)

_transitive_out_dir_subst_test = analysistest.make(_transitive_out_dir_subst_test_impl)

def cross_crate_out_dir_files_test_suite(name):
    """Test suite for cross-crate build script output directory resolution.

    Args:
        name: Name of the test suite.
    """
    cargo_build_script(
        name = "lib_build_script",
        srcs = ["lib_build.rs"],
        tags = ["manual"],
    )

    rust_library(
        name = "lib",
        srcs = ["lib.rs"],
        deps = [":lib_build_script"],
        tags = ["manual"],
    )

    cargo_build_script(
        name = "bin_link_build_script",
        srcs = ["bin_link_build.rs"],
        tags = ["manual"],
    )

    rust_binary(
        name = "bin_link",
        srcs = ["bin.rs"],
        deps = [
            ":bin_link_build_script",
            ":lib",
        ],
        tags = ["manual"],
    )

    _transitive_out_dir_subst_test(
        name = "transitive_out_dir_subst_test",
        target_under_test = ":bin_link",
    )

    # The binary requests an archive available only in the library's OUT_DIR.
    build_test(
        name = "transitive_link_test",
        targets = [":bin_link"],
    )

    # The archive belongs to another action. Its directory is available
    # as data, and the only search path comes from data_link_build_script.
    cargo_build_script(
        name = "data_link_build_script",
        srcs = ["data_link_build.rs"],
        data = [":lib_build_script"],
        build_script_env = {"NATIVE_DIR": "$(execpath :lib_build_script)"},
        tags = ["manual"],
    )

    rust_library(
        name = "data_link",
        srcs = ["lib.rs"],
        deps = [":data_link_build_script"],
        tags = ["manual"],
    )

    build_test(
        name = "data_link_test",
        targets = [":data_link"],
    )

    # rustc-flags sends the same directory through the ordinary flag file.
    # It must resolve the archive without exporting a search to dependents.
    cargo_build_script(
        name = "data_flags_build_script",
        srcs = ["data_flags_build.rs"],
        data = [":lib_build_script"],
        build_script_env = {"NATIVE_DIR": "$(execpath :lib_build_script)"},
        tags = ["manual"],
    )

    rust_library(
        name = "data_flags",
        srcs = ["lib.rs"],
        deps = [":data_flags_build_script"],
        tags = ["manual"],
    )

    build_test(
        name = "data_flags_test",
        targets = [":data_flags"],
    )

    # Only the archive is a declared input. Its parent directory reaches
    # the downstream compiler through the transitive Cargo search path.
    write_file(
        name = "native_archive",
        out = "native/libfile.a",
        content = ["!<arch>", ""],  # Empty ar archive.
        newline = "unix",
    )

    cargo_build_script(
        name = "file_link_build_script",
        srcs = ["file_link_build.rs"],
        data = [":native_archive"],
        build_script_env = {"ARCHIVE": "$(execpath :native_archive)"},
    )

    rust_library(
        name = "file_link_dep",
        srcs = ["lib.rs"],
        deps = [":file_link_build_script"],
    )

    rust_library(
        name = "file_link",
        srcs = ["file_link.rs"],
        compile_data = [":native_archive"],
        deps = [":file_link_dep"],
    )

    build_test(
        name = "file_link_test",
        targets = [":file_link"],
    )

    native.test_suite(
        name = name,
        tests = [
            ":data_flags_test",
            ":data_link_test",
            ":file_link_test",
            ":transitive_link_test",
            ":transitive_out_dir_subst_test",
        ],
    )
