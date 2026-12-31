"""Native LLVM IR profiling on Rust actions."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/toolchains:fdo_profile.bzl", "fdo_profile")
load("//rust:defs.bzl", "rust_binary", "rust_doc", "rust_library")
load("//test/unit:common.bzl", "assert_argv_contains_prefix_not", "get_bin_dir_from_action")

_CONFIG = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_toolchains": [str(Label("//test/unit/lto:shared_backends_cc_toolchain"))],
    "//command_line_option:platforms": [str(Label("@llvm//platforms:linux_x86_64"))],
    str(Label("//rust/settings:experimental_use_cc_common_link")): True,
    str(Label("//rust/settings:pipelined_compilation")): True,
}
_GENERATE = {"//command_line_option:fdo_instrument": "profiles"}
_USE = {"//command_line_option:fdo_profile": str(Label(":profile"))}
_THIN = {"//command_line_option:features": ["thin_lto"]}

def _fdo_impl(ctx):
    env = analysistest.begin(ctx)
    seen = []
    for action in analysistest.target_actions(env):
        if action.mnemonic not in ("Rustc", "RustcMetadata"):
            continue
        seen.append(action.mnemonic)
        flags = [arg for arg in action.argv if arg.startswith("-Cprofile-")]
        profiles = [f.short_path for f in action.inputs.to_list() if f.extension == "profdata"]
        if ctx.attr.phase == "use":
            asserts.equals(env, 1, len(profiles))

            # The input File keeps its configured path even when rustc sees a mapped bin directory.
            bin_dir = get_bin_dir_from_action(action)
            asserts.equals(env, ["-Cprofile-use=" + bin_dir + "/" + path for path in profiles], flags)
        else:
            asserts.equals(env, [], profiles)
            asserts.equals(env, ["-Cprofile-generate=profiles"] if ctx.attr.phase == "generate" else [], flags)
        asserts.equals(env, ctx.attr.thin, "-Clinker-plugin-lto" in action.argv)
    asserts.equals(env, ["Rustc", "RustcMetadata"], sorted(seen))
    return analysistest.end(env)

def _fdo_test(config, phase, thin = False):
    return analysistest.make(
        _fdo_impl,
        attrs = {
            "phase": attr.string(default = phase),
            "thin": attr.bool(default = thin),
        },
        config_settings = _CONFIG | config | (_THIN if thin else {"//command_line_option:features": ["-thin_lto"]}),
    )

_generate_test = _fdo_test(_GENERATE, "generate")
_use_test = _fdo_test(_USE, "use")
_thin_generate_test = _fdo_test(_GENERATE, "generate", thin = True)
_thin_use_test = _fdo_test(_USE, "use", thin = True)
_disabled_test = _fdo_test(_GENERATE, "disabled")

def _rustdoc_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [action for action in analysistest.target_actions(env) if action.mnemonic == "Rustdoc"]
    asserts.equals(env, 1, len(actions))
    for action in actions:
        assert_argv_contains_prefix_not(env, action, "-Cprofile-")
    return analysistest.end(env)

_rustdoc_test = analysistest.make(_rustdoc_impl, config_settings = _CONFIG | _GENERATE)

def _cs_fdo_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "Rust FDO does not support context-sensitive profiling")
    return analysistest.end(env)

_cs_fdo_test = analysistest.make(
    _cs_fdo_impl,
    expect_failure = True,
    config_settings = _CONFIG | {"//command_line_option:cs_fdo_instrument": "profiles"},
)

def _rustc_link_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "Rust FDO requires --@rules_rust//rust/settings:experimental_use_cc_common_link")
    return analysistest.end(env)

_rustc_link_test = analysistest.make(
    _rustc_link_impl,
    expect_failure = True,
    config_settings = _CONFIG | _GENERATE,
)

def fdo_test_suite(name):
    """Declare the FDO analysis suite.

    Args:
        name: Suite name.
    """
    if not bazel_features.cc.cc_common_is_in_rules_cc:
        return
    write_file(name = "lib_rs", out = "lib.rs", content = ["pub fn f() {}"])
    write_file(name = "main_rs", out = "main.rs", content = ["fn main() {}"])
    write_file(name = "profile_data", out = "test.profdata", content = [])
    fdo_profile(name = "profile", profile = ":profile_data")
    rust_library(name = "lib", srcs = [":lib.rs"], tags = ["manual"])
    rust_doc(name = "doc", crate = ":lib", tags = ["manual"])
    rust_library(name = "disabled", srcs = [":lib.rs"], features = ["-fdo_instrument"], tags = ["manual"])
    rust_binary(name = "bin", srcs = [":main.rs"], experimental_use_cc_common_link = 0, tags = ["manual"])
    tests = []
    for suffix, test, target in [
        ("generate", _generate_test, ":lib"),
        ("use", _use_test, ":lib"),
        ("thin_generate", _thin_generate_test, ":lib"),
        ("thin_use", _thin_use_test, ":lib"),
        ("disabled", _disabled_test, ":disabled"),
        ("rustdoc", _rustdoc_test, ":doc"),
        ("cs_fdo", _cs_fdo_test, ":lib"),
        ("rustc_link", _rustc_link_test, ":bin"),
    ]:
        test_name = suffix + "_test"
        test(
            name = test_name,
            target_under_test = target,
            target_compatible_with = select({
                "@platforms//os:linux": [],
                "@platforms//os:macos": [],
                "//conditions:default": ["@platforms//:incompatible"],
            }),
        )
        tests.append(test_name)
    native.test_suite(name = name, tests = tests)
