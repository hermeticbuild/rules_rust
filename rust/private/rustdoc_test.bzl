# Copyright 2018 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Rules for performing `rustdoc --test` on Bazel built crates"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//rust/private:clippy.bzl", "ClippyFlagsInfo", "clippy_config_directory")
load("//rust/private:clippy_toolchain.bzl", "find_clippy")
load("//rust/private:common.bzl", "rust_common")
load("//rust/private:providers.bzl", "CrateInfo", "LintsInfo")
load("//rust/private:rustdoc.bzl", "rustdoc_compile_action")
load("//rust/private:rustdoc_toolchain.bzl", "find_rustdoc")
load("//rust/private:utils.bzl", "dedent", "filter_deps", "find_toolchain", "transform_deps")

def _rust_doc_test_impl(ctx):
    """The implementation for the `rust_doc_test` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing a DefaultInfo provider
    """

    toolchain = find_toolchain(ctx)
    rustdoc_toolchain = find_rustdoc(ctx, toolchain)
    if not rustdoc_toolchain:
        fail("{}: no `rustdoc_toolchain` is registered for the current platform and the `rust_toolchain` has no `rust_doc`".format(ctx.label))

    crate = ctx.attr.crate[rust_common.crate_info]

    deps, proc_macro_deps = filter_deps(ctx)
    deps = transform_deps(deps)
    proc_macro_deps = transform_deps(proc_macro_deps)

    crate_info = rust_common.create_crate_info(
        name = crate.name,
        type = crate.type,
        root = crate.root,
        root_path = crate.root_path,
        srcs = crate.srcs,
        deps = depset(deps, transitive = [crate.deps]),
        proc_macro_deps = depset(proc_macro_deps, transitive = [crate.proc_macro_deps]),
        aliases = crate.aliases,
        output = crate.output,
        edition = crate.edition,
        rustc_env = crate.rustc_env,
        rustc_env_files = crate.rustc_env_files,
        is_test = True,
        compile_data = crate.compile_data,
        compile_data_targets = crate.compile_data_targets,
        wrapped_crate_type = crate.type,
        owner = ctx.label,
    )

    test_runner_name = ctx.label.name
    if ctx.executable._test_runner.extension:
        test_runner_name += "." + ctx.executable._test_runner.extension

    test_runner = ctx.actions.declare_file(test_runner_name)
    stdout_file = ctx.actions.declare_file(test_runner.basename + ".stdout", sibling = test_runner)
    stderr_file = ctx.actions.declare_file(test_runner.basename + ".stderr", sibling = test_runner)
    exit_code_file = ctx.actions.declare_file(test_runner.basename + ".exit_code", sibling = test_runner)

    # Add the current crate as an extern for the compile action.
    rustdoc_flags = ctx.actions.args()
    rustdoc_flags.add_all(
        [crate_info.output],
        format_each = "--extern={}=%s".format(crate_info.name),
        expand_directories = False,
    )
    rustdoc_flags.add("--test")
    rustdoc_flags.add_all(ctx.attr.rustdoc_flags)

    clippy = None
    if ctx.attr.clippy:
        if toolchain.channel != "nightly":
            fail("{}: Clippy for doctests requires a nightly Rust toolchain".format(ctx.label))
        clippy = find_clippy(ctx, toolchain)
        if not clippy:
            fail("{}: no Clippy driver is available for the current toolchain".format(ctx.label))
        rustdoc_flags.add_all(["-Zunstable-options", "--test-builder"])
        rustdoc_flags.add(clippy.clippy_driver)

    action = rustdoc_compile_action(
        ctx = ctx,
        rust_toolchain = toolchain,
        rustdoc_toolchain = rustdoc_toolchain,
        crate_info = crate_info,
        rustdoc_flags = rustdoc_flags,
        is_test = True,
    )

    inputs = action.inputs
    if clippy:
        lints = ctx.attr.crate[LintsInfo] if LintsInfo in ctx.attr.crate else None
        flags = lints.rustc_lint_flags + lints.clippy_lint_flags if lints else []
        files = lints.rustc_lint_files + lints.clippy_lint_files if lints else []
        overrides = ctx.attr._clippy_flags[ClippyFlagsInfo].clippy_flags + ctx.attr._clippy_flag[ClippyFlagsInfo].clippy_flags
        if not (flags or files or overrides):
            flags = ["-Dwarnings"]
        rustdoc_flags.add_all(clippy.extra_clippy_flags + flags, format_each = "--doctest-build-arg=%s")
        if overrides:
            override_file = ctx.actions.declare_file(ctx.label.name + ".clippy-overrides")
            ctx.actions.write(override_file, "\n".join(overrides) + "\n")
            files = files + [override_file]
        action.process_wrapper_flags.add_all(files, before_each = "--doctest-build-args-file")

        config = ctx.file._clippy_config
        action.env["CLIPPY_CONF_DIR"] = "${{pwd}}/{}".format(clippy_config_directory(config))
        inputs = depset([config] + files, transitive = [inputs, clippy.all_files])

    action.process_wrapper_flags.add("--stdout-file", stdout_file)
    action.process_wrapper_flags.add("--stderr-file", stderr_file)
    action.process_wrapper_flags.add("--captured-exit-code-file", exit_code_file)

    # The stdout is cached, and libtest lists tests in completion order with
    # wall-clock durations, so a passing run would write different bytes each
    # time. A failing run keeps it for the failure details.
    action.process_wrapper_flags.add("--discard-stdout-on-success", "true")

    ctx.actions.run(
        mnemonic = "RustdocTest",
        progress_message = "Running Rustdoc test for %{label}",
        executable = action.executable,
        inputs = inputs,
        tools = action.tools,
        arguments = action.arguments,
        env = action.env,
        outputs = [stdout_file, stderr_file, exit_code_file],
        toolchain = Label("//rust:toolchain_type"),
        # execution_requirements = {"supports-path-mapping": ""} if action.supports_path_mapping else None,
    )

    ctx.actions.symlink(
        output = test_runner,
        target_file = ctx.executable._test_runner,
        is_executable = True,
    )

    runfiles = ctx.runfiles(files = [stdout_file, stderr_file, exit_code_file])
    runfiles = runfiles.merge(ctx.attr._test_runner[DefaultInfo].default_runfiles)

    return [DefaultInfo(
        files = depset([test_runner]),
        runfiles = runfiles,
        executable = test_runner,
    )]

rust_doc_test = rule(
    implementation = _rust_doc_test_impl,
    attrs = {
        "clippy": attr.bool(
            doc = "Compile doctests with Clippy and the crate's lint configuration. Requires a nightly Rust toolchain.",
        ),
        "crate": attr.label(
            doc = (
                "The label of the target to generate code documentation for. " +
                "`rust_doc_test` can generate HTML code documentation for the " +
                "source files of `rust_library` or `rust_binary` targets."
            ),
            providers = [rust_common.crate_info],
            mandatory = True,
        ),
        "crate_features": attr.string_list(
            doc = dedent("""\
                List of features to enable for the crate being documented.
            """),
        ),
        "deps": attr.label_list(
            doc = dedent("""\
                List of other libraries to be linked to this library target.

                These can be either other `rust_library` targets or `cc_library` targets if
                linking a native library.
            """),
            providers = [[CrateInfo], [CcInfo]],
        ),
        "proc_macro_deps": attr.label_list(
            doc = dedent("""\
                List of `rust_proc_macro` targets used to help build this library target.
            """),
            cfg = "exec",
            providers = [rust_common.crate_info],
        ),
        "rustdoc_flags": attr.string_list(
            doc = dedent("""\
                List of flags passed to `rustdoc`.

                These strings are subject to Make variable expansion for predefined
                source/output path variables like `$location`, `$execpath`, and
                `$rootpath`. This expansion is useful if you wish to pass a generated
                file of arguments to rustc: `@$(location //package:target)`.
            """),
        ),
        "_clippy_config": attr.label(
            allow_single_file = True,
            default = Label("//rust/settings:clippy.toml"),
        ),
        "_clippy_flag": attr.label(
            default = Label("//rust/settings:clippy_flag"),
        ),
        "_clippy_flags": attr.label(
            default = Label("//rust/settings:clippy_flags"),
        ),
        "_test_runner": attr.label(
            doc = "A binary used for replaying rustdoc test build action results.",
            cfg = config.exec("test"),
            default = Label("//rust/private:captured_output_test_runner"),
            executable = True,
        ),
    },
    test = True,
    fragments = ["cpp"],
    toolchains = [
        str(Label("//rust:toolchain_type")),
        config_common.toolchain_type(rust_common.rustdoc_toolchain_type, mandatory = False),
        config_common.toolchain_type(rust_common.clippy_toolchain_type, mandatory = False),
    ] + use_cc_toolchain(mandatory = False),
    doc = dedent("""\
        Runs Rust documentation tests.

        Example:

        Suppose you have the following directory structure for a Rust library crate:

        ```output
        [workspace]/
        WORKSPACE
        hello_lib/
            BUILD
            src/
                lib.rs
        ```

        To run [documentation tests][doc-test] for the `hello_lib` crate, define a `rust_doc_test` \
        target that depends on the `hello_lib` `rust_library` target:

        [doc-test]: https://doc.rust-lang.org/book/documentation.html#documentation-as-tests

        ```python
        package(default_visibility = ["//visibility:public"])

        load("@rules_rust//rust:defs.bzl", "rust_library", "rust_doc_test")

        rust_library(
            name = "hello_lib",
            srcs = ["src/lib.rs"],
        )

        rust_doc_test(
            name = "hello_lib_doc_test",
            crate = ":hello_lib",
        )
        ```

        Running `bazel test //hello_lib:hello_lib_doc_test` will run all documentation tests for the `hello_lib` library crate.

        The documentation tests run in a build action whose output is cached, and the test replays it. \
        When every documentation test passes, the replay prints nothing to stdout, so that the cached \
        output is the same on every run. When one fails, it prints rustdoc's full output.
    """),
)
