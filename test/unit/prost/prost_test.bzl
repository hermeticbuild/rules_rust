"""Tests generation and compilation by the Prost aspect."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

# buildifier: disable=bzl-visibility
load("//extensions/prost/private:prost.bzl", "rust_prost_aspect")
load("//test/unit:common.bzl", "assert_argv_contains")

def _prost_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    proto = analysistest.target_under_test(env)
    src = proto[OutputGroupInfo].rust_generated_srcs.to_list()[0]

    # Older protobuf versions keep configured paths. Both package files must
    # follow the Rust source under either layout.
    generators = [a for a in proto.actions if a.mnemonic == "GenProto"]
    asserts.equals(env, 1, len(generators), "Expected one GenProto action")
    for generator in generators:
        out = [arg for arg in generator.argv if arg.startswith("--out_librs=")][0]
        directory = out.removeprefix("--out_librs=").rpartition("/")[0]
        assert_argv_contains(env, generator, "--dep_package_info=" + directory + "/person_proto.prost_package_info")
        assert_argv_contains(env, generator, "--package_info_output=greeting_proto=" + directory + "/greeting_proto.prost_package_info")

    identity = "%s_g2" % abs(hash(src.short_path) + hash(repr(proto.label)))
    for mnemonic in ("Rustc", "RustcMetadata"):
        action = [a for a in proto.actions if a.mnemonic == mnemonic][0]
        assert_argv_contains(env, action, "bazel-out/cfg/bin/" + src.short_path)
        assert_argv_contains(env, action, "--codegen=metadata=-" + identity)
        assert_argv_contains(env, action, "--codegen=extra-filename=-" + identity)
    return analysistest.end(env)

prost_path_mapping_test = analysistest.make(
    _prost_path_mapping_test_impl,
    config_settings = {
        "//command_line_option:experimental_output_paths": "strip",
        "//command_line_option:extra_toolchains": [str(Label(":toolchain")), "@llvm//toolchain:all"],
        str(Label("//rust/settings:generated_crate_variant")): 2,
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
    extra_target_under_test_aspects = [rust_prost_aspect],
)
