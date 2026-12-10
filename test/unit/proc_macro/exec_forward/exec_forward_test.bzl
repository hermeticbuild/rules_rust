"""Analysis tests for proc macros that forward their exec-configured build."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//rust:defs.bzl", "rust_analyzer_aspect", "rust_clippy_aspect", "rustfmt_aspect")
load("//rust/private:providers.bzl", "CrateInfo", "DepInfo", "ProcMacroExecInfo", "RustAnalyzerInfo")
load("//rust/private:utils.bzl", "encode_label_as_crate_name")

_ProcMacroDepsInfo = provider(
    doc = "The labels in a target's `proc_macro_deps` attribute.",
    fields = ["labels"],
)

def _proc_macro_deps_aspect_impl(_target, ctx):
    return [_ProcMacroDepsInfo(labels = [dep.label for dep in getattr(ctx.rule.attr, "proc_macro_deps", [])])]

_proc_macro_deps_aspect = aspect(implementation = _proc_macro_deps_aspect_impl)

def _same_config_transition_impl(settings, _attr):
    return {"//command_line_option:compilation_mode": settings["//command_line_option:compilation_mode"]}

_same_config_transition = transition(
    implementation = _same_config_transition_impl,
    inputs = ["//command_line_option:compilation_mode"],
    outputs = ["//command_line_option:compilation_mode"],
)

def _transitioned_forwarder_impl(ctx):
    actual = ctx.attr.actual[0]
    return [
        actual[CrateInfo],
        actual[DepInfo],
        actual[DefaultInfo],
        actual[InstrumentedFilesInfo],
        actual[ProcMacroExecInfo],
    ]

transitioned_forwarder = rule(
    implementation = _transitioned_forwarder_impl,
    doc = "Wraps a proc macro forwarder behind a Starlark transition, which turns `actual` into a list.",
    provides = [CrateInfo, DepInfo, ProcMacroExecInfo],
    attrs = {
        "actual": attr.label(
            cfg = _same_config_transition,
            mandatory = True,
            providers = [ProcMacroExecInfo],
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _rustc_action(env, target):
    actions = [action for action in target.actions if action.mnemonic == "Rustc"]
    asserts.true(env, len(actions) > 0, "{} has no Rustc action".format(target.label))
    return actions[0] if actions else None

def _crate_inputs(action):
    """Maps crate names to the output roots of the crate files this package feeds to `action`."""
    roots = {}
    for f in action.inputs.to_list():
        if f.extension not in ("rlib", "rmeta", "so", "dylib", "dll") or "exec_forward" not in f.short_path:
            continue
        name = f.basename.removeprefix("lib").split("-")[0].split(".")[0]
        roots.setdefault(name, []).append(f.root.path)
    return roots

def _assert_exec(env, roots, crate, is_exec):
    asserts.true(env, crate in roots, "{} is not an input".format(crate))
    for root in roots.get(crate, []):
        asserts.equals(env, is_exec, "-exec" in root, "{} is built in {}".format(crate, root))

def _plain_deps_stay_in_target_config_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], target[_ProcMacroDepsInfo].labels)
    action = _rustc_action(env, target)
    if action:
        roots = _crate_inputs(action)
        _assert_exec(env, roots, "answer_macro", True)
        _assert_exec(env, roots, "plain", False)
    return analysistest.end(env)

def _proc_macro_from_exec_impl(ctx):
    env = analysistest.begin(ctx)
    action = _rustc_action(env, analysistest.target_under_test(env))
    if action:
        roots = _crate_inputs(action)
        _assert_exec(env, roots, "answer_macro", True)
        _assert_exec(env, roots, "plain", False)
        externs = [arg for arg in action.argv if arg.startswith("--extern=answer_macro=")]
        asserts.equals(env, 1, len(externs), "expected one --extern for answer_macro, got {}".format(externs))
    return analysistest.end(env)

def _fails_with_hint_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "lists the proc macro")
    asserts.expect_failure(env, "without an exec-configured copy")
    return analysistest.end(env)

def _analyzes_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, analysistest.target_under_test(env) != None)
    return analysistest.end(env)

def _test_of_proc_macro_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    action = _rustc_action(env, target)
    if action:
        for output in action.outputs.to_list():
            asserts.false(env, "-exec" in output.root.path, "the test is built in " + output.root.path)
        _assert_exec(env, _crate_inputs(action), "macro_dep", False)
    data = [f for f in target[DefaultInfo].default_runfiles.files.to_list() if f.basename == "answer_macro_data.txt"]
    asserts.true(env, len(data) > 0, "the test misses the proc macro's data")
    for f in data:
        asserts.false(env, "-exec" in f.root.path, "the proc macro's data is built in " + f.root.path)
    return analysistest.end(env)

def _instrumented_files_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, InstrumentedFilesInfo in target)
    if InstrumentedFilesInfo in target:
        files = [f.basename for f in target[InstrumentedFilesInfo].instrumented_files.to_list()]
        asserts.true(env, "answer_macro.rs" in files, "instrumented files: {}".format(files))
    return analysistest.end(env)

def _rust_analyzer_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[RustAnalyzerInfo]
    crate = target[CrateInfo]
    asserts.equals(env, crate.name, info.crate.name)
    asserts.equals(env, crate.output, info.proc_macro_dylib)
    asserts.true(env, len(target[OutputGroupInfo].rust_analyzer_crate_spec.to_list()) > 0)
    return analysistest.end(env)

def _lint_aspects_impl(ctx):
    env = analysistest.begin(ctx)
    groups = analysistest.target_under_test(env)[OutputGroupInfo]
    for group in ("clippy_checks", "rustfmt_checks"):
        asserts.true(env, hasattr(groups, group) and len(getattr(groups, group).to_list()) > 0, "no " + group)
    return analysistest.end(env)

def _transitive_lint_test_impl(ctx):
    env = analysistest.begin(ctx)
    runfiles = [f.basename for f in analysistest.target_under_test(env)[DefaultInfo].default_runfiles.files.to_list()]
    for marker in ctx.attr.markers:
        asserts.true(env, marker in runfiles, "{} is not checked: {}".format(marker, runfiles))
    return analysistest.end(env)

def _renamed_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    expected = encode_label_as_crate_name(target.label.package, "answer_macro")
    asserts.equals(env, expected, target[CrateInfo].name)
    return analysistest.end(env)

plain_deps_stay_in_target_config_test = analysistest.make(
    _plain_deps_stay_in_target_config_impl,
    extra_target_under_test_aspects = [_proc_macro_deps_aspect],
)
proc_macro_from_exec_test = analysistest.make(_proc_macro_from_exec_impl)
fails_with_hint_test = analysistest.make(_fails_with_hint_impl, expect_failure = True)
analyzes_test = analysistest.make(_analyzes_impl)
test_of_proc_macro_test = analysistest.make(_test_of_proc_macro_impl)
instrumented_files_test = analysistest.make(
    _instrumented_files_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        "//command_line_option:instrumentation_filter": "//test/unit/proc_macro/exec_forward[:/]",
    },
)
rust_analyzer_test = analysistest.make(_rust_analyzer_impl, extra_target_under_test_aspects = [rust_analyzer_aspect])
lint_aspects_test = analysistest.make(_lint_aspects_impl, extra_target_under_test_aspects = [rust_clippy_aspect, rustfmt_aspect])
transitive_lint_test = analysistest.make(_transitive_lint_test_impl, attrs = {"markers": attr.string_list()})
renamed_test = analysistest.make(
    _renamed_impl,
    config_settings = {str(Label("//rust/settings:rename_first_party_crates")): True},
)

def exec_forward_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    tests = []

    def _add(test, test_name, target, **kwargs):
        test(name = test_name, target_under_test = target, **kwargs)
        tests.append(":" + test_name)

    _add(plain_deps_stay_in_target_config_test, "plain_deps_stay_in_target_config_test", ":user")
    _add(proc_macro_from_exec_test, "proc_macro_deps_still_work_test", ":proc_macro_deps_user")
    _add(proc_macro_from_exec_test, "raw_proc_macro_in_proc_macro_deps_test", ":raw_in_proc_macro_deps_user")
    _add(proc_macro_from_exec_test, "transitioned_forwarder_test", ":transitioned_user")
    _add(fails_with_hint_test, "raw_proc_macro_in_deps_fails_test", ":raw_in_deps_user")
    _add(analyzes_test, "doc_test_analyzes_test", ":user_doc_test")
    _add(test_of_proc_macro_test, "test_of_proc_macro_test", ":answer_macro_test")
    _add(instrumented_files_test, "instrumented_files_test", ":answer_macro")
    _add(rust_analyzer_test, "rust_analyzer_test", ":answer_macro")
    _add(rust_analyzer_test, "transitioned_rust_analyzer_test", ":transitioned_macro")
    _add(lint_aspects_test, "lint_aspects_test", ":answer_macro")
    _add(lint_aspects_test, "generated_srcs_lint_aspects_test", ":generated_srcs_macro")
    _add(
        transitive_lint_test,
        "transitive_clippy_test",
        ":user_clippy_test",
        markers = ["answer_macro__proc_macro.clippy.ok", "macro_dep.clippy.ok", "plain.clippy.ok", "user.clippy.ok"],
    )
    _add(
        transitive_lint_test,
        "transitive_rustfmt_test",
        ":user_rustfmt_test",
        markers = ["answer_macro__proc_macro.rustfmt.ok", "macro_dep.rustfmt.ok", "plain.rustfmt.ok", "user.rustfmt.ok"],
    )
    _add(
        transitive_lint_test,
        "transitioned_transitive_clippy_test",
        ":transitioned_user_clippy_test",
        markers = ["answer_macro__proc_macro.clippy.ok", "macro_dep.clippy.ok"],
    )
    _add(renamed_test, "renamed_test", ":answer_macro__proc_macro")

    native.test_suite(
        name = name,
        tests = tests,
    )
