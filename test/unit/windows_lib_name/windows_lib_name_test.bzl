"""Tests for Windows-specific library naming and link flags."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("//rust/private:rustc.bzl", "portable_link_flags")

# buildifier: disable=bzl-visibility
load("//rust/private:utils.bzl", "determine_lib_name", "get_lib_name_default", "get_lib_name_for_windows")

# buildifier: disable=provider-params
LinkFlagsInfo = provider(fields = {"archive": "File", "flags": "List[str]"})

def _portable_link_flags_probe_impl(ctx):
    lib_artifact = ctx.actions.declare_file(ctx.attr.lib_basename)
    ctx.actions.write(lib_artifact, "", is_executable = False)
    library_to_link = struct(
        static_library = lib_artifact,
        pic_static_library = None,
        dynamic_library = None,
        interface_library = None,
        alwayslink = False,
    )

    get_lib_name = get_lib_name_for_windows if ctx.attr.flavor_msvc else get_lib_name_default
    flags = portable_link_flags(
        lib = library_to_link,
        artifact = lib_artifact,
        bundle_static = False,
        get_lib_name = get_lib_name,
    )

    return [
        DefaultInfo(files = depset([])),
        LinkFlagsInfo(archive = lib_artifact, flags = flags),
    ]

portable_link_flags_probe = rule(
    implementation = _portable_link_flags_probe_impl,
    attrs = {
        "flavor_msvc": attr.bool(default = False),
        "lib_basename": attr.string(mandatory = True),
    },
)

def _portable_link_flags_windows_test_impl(ctx):
    env = analysistest.begin(ctx)
    actual = analysistest.target_under_test(env)[LinkFlagsInfo]

    asserts.equals(
        env,
        ["-llink-arg=" + actual.archive.path, "-Clink-arg=" + actual.archive.path],
        actual.flags,
    )
    return analysistest.end(env)

portable_link_flags_windows_test = analysistest.make(_portable_link_flags_windows_test_impl)

def _windows_toolchain(abi, staticlib_ext):
    return struct(
        dylib_ext = ".dll",
        staticlib_ext = staticlib_ext,
        target_abi = abi,
        target_arch = "x86_64",
        target_os = "windows",
        target_triple = "x86_64-pc-windows-{}".format(abi),
    )

def _staticlib_name_windows_gnu_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "staticlib",
        toolchain = _windows_toolchain("gnu", ".a"),
    )

    asserts.equals(env, "libnative_dep.a", actual)
    return unittest.end(env)

staticlib_name_windows_gnu_test = unittest.make(_staticlib_name_windows_gnu_test_impl)

def _staticlib_name_windows_gnullvm_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "staticlib",
        toolchain = _windows_toolchain("gnullvm", ".a"),
    )

    asserts.equals(env, "libnative_dep.a", actual)
    return unittest.end(env)

staticlib_name_windows_gnullvm_test = unittest.make(_staticlib_name_windows_gnullvm_test_impl)

def _staticlib_name_windows_msvc_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "staticlib",
        toolchain = _windows_toolchain("msvc", ".lib"),
    )

    asserts.equals(env, "native_dep.lib", actual)
    return unittest.end(env)

staticlib_name_windows_msvc_test = unittest.make(_staticlib_name_windows_msvc_test_impl)

def _cdylib_name_windows_gnu_test_impl(ctx):
    env = unittest.begin(ctx)

    actual = determine_lib_name(
        name = "native_dep",
        crate_type = "cdylib",
        toolchain = _windows_toolchain("gnu", ".a"),
    )

    asserts.equals(env, "native_dep.dll", actual)
    return unittest.end(env)

cdylib_name_windows_gnu_test = unittest.make(_cdylib_name_windows_gnu_test_impl)

def _define_targets():
    portable_link_flags_probe(
        name = "portable_link_flags_windows_gnu_probe",
        flavor_msvc = False,
        lib_basename = "libfoo.dll.a",
    )
    portable_link_flags_probe(
        name = "portable_link_flags_windows_msvc_probe",
        flavor_msvc = True,
        lib_basename = "libfoo.dll.lib",
    )

def windows_lib_name_test_suite(name):
    """Entry-point macro for Windows library naming tests.

    Args:
        name: test suite name
    """
    _define_targets()

    portable_link_flags_windows_test(
        name = "portable_link_flags_windows_gnu_test",
        target_under_test = ":portable_link_flags_windows_gnu_probe",
    )
    portable_link_flags_windows_test(
        name = "portable_link_flags_windows_msvc_test",
        target_under_test = ":portable_link_flags_windows_msvc_probe",
    )
    staticlib_name_windows_gnu_test(
        name = "staticlib_name_windows_gnu_test",
    )
    staticlib_name_windows_gnullvm_test(
        name = "staticlib_name_windows_gnullvm_test",
    )
    staticlib_name_windows_msvc_test(
        name = "staticlib_name_windows_msvc_test",
    )
    cdylib_name_windows_gnu_test(
        name = "cdylib_name_windows_gnu_test",
    )
    native.test_suite(
        name = name,
        tests = [
            ":portable_link_flags_windows_gnu_test",
            ":portable_link_flags_windows_msvc_test",
            ":staticlib_name_windows_gnu_test",
            ":staticlib_name_windows_gnullvm_test",
            ":staticlib_name_windows_msvc_test",
            ":cdylib_name_windows_gnu_test",
        ],
    )
