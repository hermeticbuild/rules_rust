"""Analysis tests for the `use_cc_toolchain` attribute of `cargo_build_script`.

The disabled paths check that no cc toolchain is used. The enabled path checks
that the target toolchain is exposed to cc-rs as `TARGET_*`. `HOST_*` is
covered by the `cross_cc_toolchain` suite.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//cargo:defs.bzl", "cargo_build_script")

_USE_CC_TOOLCHAIN_FLAG = str(Label("//cargo/settings:use_cc_toolchain"))

def _find_cargo_action(actions):
    """Return the `CargoBuildScriptRun` action from a target's action list.

    Args:
        actions (list[Action]): The actions registered by the target under test.

    Returns:
        Action: The `CargoBuildScriptRun` action. Fails if none is present.
    """
    for action in actions:
        if action.mnemonic == "CargoBuildScriptRun":
            return action
    fail("Could not find CargoBuildScriptRun action")

def _assert_cc_toolchain_absent_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    for var in ("CC", "CXX", "AR"):
        asserts.equals(env, None, cargo_action.env.get(var))
    return analysistest.end(env)

_cc_toolchain_absent_with_flag_disabled_test = analysistest.make(
    impl = _assert_cc_toolchain_absent_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: False},
)

_cc_toolchain_absent_with_flag_enabled_test = analysistest.make(
    impl = _assert_cc_toolchain_absent_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: True},
)

def _assert_host_and_target_tools_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    for var in ("CC", "CXX", "AR"):
        asserts.true(
            env,
            cargo_action.env.get("TARGET_" + var, "") != "",
            "expected env var TARGET_{} to be set".format(var),
        )
        asserts.false(
            env,
            "HOST_" + var in cargo_action.env,
            "expected env var HOST_{} to be unset when HOST == TARGET".format(var),
        )
    return analysistest.end(env)

_host_and_target_tools_test = analysistest.make(
    impl = _assert_host_and_target_tools_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: True},
)

def _assert_host_and_target_tools_absent_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)
    for var in ("CC", "CXX", "AR"):
        for prefix in ("HOST_", "TARGET_"):
            asserts.false(
                env,
                prefix + var in cargo_action.env,
                "expected env var {}{} to be unset".format(prefix, var),
            )
    return analysistest.end(env)

_host_and_target_tools_absent_test = analysistest.make(
    impl = _assert_host_and_target_tools_absent_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: False},
)

def _assert_build_script_env_cc_wins_impl(ctx):
    env = analysistest.begin(ctx)
    cargo_action = _find_cargo_action(analysistest.target_under_test(env).actions)

    # cc-rs reads `TARGET_CC` before `CC`, so the toolchain's must not hide the user's `CC`.
    asserts.equals(env, "custom-cc", cargo_action.env.get("CC"))
    asserts.false(env, "TARGET_CC" in cargo_action.env, "expected TARGET_CC to be unset when build_script_env sets CC")
    asserts.equals(env, "custom-target-ar", cargo_action.env.get("TARGET_AR"))
    asserts.true(
        env,
        cargo_action.env.get("TARGET_CXX", "") != "",
        "expected TARGET_CXX from the cc toolchain when build_script_env leaves CXX alone",
    )
    return analysistest.end(env)

_build_script_env_cc_wins_test = analysistest.make(
    impl = _assert_build_script_env_cc_wins_impl,
    config_settings = {_USE_CC_TOOLCHAIN_FLAG: True},
)

def use_cc_toolchain_test_suite(name):
    """Instantiates analysis tests covering `cargo_build_script.use_cc_toolchain`.

    Args:
        name (str): The name of the test suite.
    """
    cargo_build_script(
        name = "build_script_default",
        edition = "2018",
        srcs = ["build.rs"],
        tags = ["manual"],
    )

    cargo_build_script(
        name = "build_script_disabled",
        edition = "2018",
        srcs = ["build.rs"],
        use_cc_toolchain = False,
        tags = ["manual"],
    )

    cargo_build_script(
        name = "build_script_custom_cc",
        edition = "2018",
        srcs = ["build.rs"],
        build_script_env = {
            "AR": "custom-ar",
            "CC": "custom-cc",
            "TARGET_AR": "custom-target-ar",
        },
        tags = ["manual"],
    )

    # Attribute unset (`-1`) + flag flipped off => no toolchain.
    _cc_toolchain_absent_with_flag_disabled_test(
        name = "default_attr_follows_disabled_flag_test",
        target_under_test = ":build_script_default",
    )

    # Attribute explicitly disabled (`0`) wins over either flag value.
    _cc_toolchain_absent_with_flag_disabled_test(
        name = "disabled_attr_matches_disabled_flag_test",
        target_under_test = ":build_script_disabled",
    )
    _cc_toolchain_absent_with_flag_enabled_test(
        name = "disabled_attr_overrides_enabled_flag_test",
        target_under_test = ":build_script_disabled",
    )

    _host_and_target_tools_test(
        name = "host_and_target_tools_test",
        target_under_test = ":build_script_default",
    )
    _host_and_target_tools_absent_test(
        name = "host_and_target_tools_absent_test",
        target_under_test = ":build_script_disabled",
    )

    _build_script_env_cc_wins_test(
        name = "build_script_env_cc_wins_test",
        target_under_test = ":build_script_custom_cc",
    )

    native.test_suite(
        name = name,
        tests = [
            ":build_script_env_cc_wins_test",
            ":default_attr_follows_disabled_flag_test",
            ":disabled_attr_matches_disabled_flag_test",
            ":disabled_attr_overrides_enabled_flag_test",
            ":host_and_target_tools_test",
            ":host_and_target_tools_absent_test",
        ],
    )
