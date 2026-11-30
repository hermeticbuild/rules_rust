"""Unittests for rust rules."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc:cc_import.bzl", "cc_import")
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load(
    "//rust:defs.bzl",
    "rust_binary",
    "rust_library",
    "rust_shared_library",
    "rust_static_library",
    "rust_test",
)

def _check_runfiles_test_impl(env, target):
    runfile_basenames = [
        file.basename
        for file in target[DefaultInfo].default_runfiles.files.to_list()
    ]

    env.expect.that_collection(runfile_basenames).contains("libbar.so")

    # cc_libraries put shared libs to data runfiles even when linking statically
    # and there is a static library alternative. We must be careful not to put
    # these shared libs to default runfiles.
    env.expect.that_collection(runfile_basenames).not_contains(
        "libtest_Sunit_Scheck_Urunfiles_Slibcc_Ulib.so",
    )

def _check_runfiles_lib_test(name):
    util.helper_target(
        rust_library,
        name = name + "_foo_lib",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":libbar.so", ":cc_lib"],
    )

    analysis_test(
        name = name,
        target = ":" + name + "_foo_lib",
        impl = _check_runfiles_test_impl,
    )

def _check_runfiles_bin_test(name):
    util.helper_target(
        rust_binary,
        name = name + "_foo_bin",
        srcs = ["foo_main.rs"],
        edition = "2018",
        deps = [":libbar.so"],
    )

    analysis_test(
        name = name,
        target = ":" + name + "_foo_bin",
        impl = _check_runfiles_test_impl,
    )

def _check_runfiles_dylib_test(name):
    util.helper_target(
        rust_shared_library,
        name = name + "_foo_dylib",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":libbar.so"],
    )

    analysis_test(
        name = name,
        target = ":" + name + "_foo_dylib",
        impl = _check_runfiles_test_impl,
    )

def _check_runfiles_static_test(name):
    util.helper_target(
        rust_static_library,
        name = name + "_foo_static",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":libbar.so"],
    )

    analysis_test(
        name = name,
        target = ":" + name + "_foo_static",
        impl = _check_runfiles_test_impl,
    )

def _imported_dylib_targets():
    # buildifier: disable=native-cc
    util.helper_target(
        cc_binary,
        name = "libimported.so",
        srcs = ["bar.cc"],
        linkshared = True,
    )

    # A cc_import, unlike the cc_binary above, exposes the dylib only through
    # its CcInfo linking context -- its own runfiles are empty.
    # Restricted to Linux/macOS: on Windows a cc_import of a shared library
    # also needs an interface_library (.lib) to link against, which this
    # minimal fixture does not produce. The runfiles behaviour under test is
    # platform-independent, so skipping Windows keeps the fixture simple.
    util.helper_target(
        cc_import,
        name = "imported_cc_lib",
        shared_library = ":libimported.so",
    )

    _non_windows = select({
        "@platforms//os:windows": ["@platforms//:incompatible"],
        "//conditions:default": [],
    })

    util.helper_target(
        rust_library,
        name = "imported_dylib_lib",
        srcs = ["foo.rs"],
        edition = "2018",
        deps = [":imported_cc_lib"],
        target_compatible_with = _non_windows,
    )

    util.helper_target(
        rust_binary,
        name = "imported_dylib_bin",
        srcs = ["foo_main.rs"],
        edition = "2018",
        deps = [":imported_cc_lib"],
        target_compatible_with = _non_windows,
    )

    # Reaches the dylib through `crate`, not `deps`.
    util.helper_target(
        rust_test,
        name = "imported_dylib_test",
        crate = ":imported_dylib_lib",
        target_compatible_with = _non_windows,
    )

def _check_imported_dylib_runfiles_test_impl(env, target):
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    env.expect.that_collection([f.basename for f in runfiles]).contains("libimported.so")

def _check_imported_dylib_runfiles_bin_test(name):
    analysis_test(
        name = name,
        target = ":imported_dylib_bin",
        impl = _check_imported_dylib_runfiles_test_impl,
    )

def _check_imported_dylib_runfiles_test_test(name):
    analysis_test(
        name = name,
        target = ":imported_dylib_test",
        impl = _check_imported_dylib_runfiles_test_impl,
    )

def check_runfiles_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    util.helper_target(
        cc_library,
        name = "cc_lib",
        srcs = ["bar.cc"],
    )

    # buildifier: disable=native-cc
    util.helper_target(
        cc_binary,
        name = "libbar.so",
        srcs = ["bar.cc"],
        linkshared = True,
    )

    _imported_dylib_targets()

    test_suite(
        name = name,
        tests = [
            _check_runfiles_lib_test,
            _check_runfiles_bin_test,
            _check_runfiles_dylib_test,
            _check_runfiles_static_test,
            _check_imported_dylib_runfiles_bin_test,
            _check_imported_dylib_runfiles_test_test,
        ],
    )
