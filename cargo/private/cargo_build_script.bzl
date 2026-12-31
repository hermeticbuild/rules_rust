"""Rules for Cargo build scripts (`build.rs` files)"""

load("@apple_support//lib:apple_support.bzl", "apple_support")
load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:find_cc_toolchain.bzl", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("//cargo/private:cargo_toolchain.bzl", "cargo_version_mismatch", "find_cargo")
load("//rust:defs.bzl", "rust_common")
load("//rust:rust_common.bzl", "BuildInfo", "DepInfo")

# buildifier: disable=bzl-visibility
load("//rust/private:cargo_roots.bzl", "bind_cargo_roots")

# buildifier: disable=bzl-visibility
load("//rust/private:location_expansion.bzl", "location_expansion")

# buildifier: disable=bzl-visibility
load(
    "//rust/private:rustc.bzl",
    "collect_cfg_query_rustc_flags",
    "get_compilation_mode_opts",
    "has_generated_rustc_flags",
    "linker",
)

# buildifier: disable=bzl-visibility
load(
    "//rust/private:utils.bzl",
    "dedent",
    "deduplicate",
    "expand_dict_value_locations",
    "find_cc_toolchain",
    "find_toolchain",
    _name_to_crate_name = "name_to_crate_name",
)

# Reexport for cargo_build_script_wrapper.bzl
name_to_crate_name = _name_to_crate_name

# Keep this short: it is part of CARGO_MANIFEST_DIR on Windows.
_CARGO_MANIFEST_DIR = "m"

def _cargo_build_script_runfiles_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(output = exe, content = "", is_executable = True)

    runfiles = ctx.runfiles(files = ctx.files.data)

    return [
        DefaultInfo(
            files = depset([exe]),
            runfiles = runfiles,
            executable = exe,
        ),
    ]

cargo_build_script_runfiles = rule(
    doc = """\
A rule for producing runfiles for `cargo_build_script` data dependencies.

This rule creates a runfiles tree from `data` files and produces a fake executable
so that Bazel's runfiles mechanics can be used. The fake executable is never run
and is filtered out when merging runfiles.

The script binary is passed directly to `cargo_build_script` via its `script` attribute
rather than going through this rule.
""",
    implementation = _cargo_build_script_runfiles_impl,
    attrs = {
        "data": attr.label_list(
            doc = "Data required by the build script.",
            allow_files = True,
        ),
    },
    executable = True,
)

def _native_config(ctx, toolchain, cc_toolchain, feature_configuration):
    link = linker.configure(ctx, "bin", toolchain, cc_toolchain, feature_configuration, None, False)
    c, cxx = None, None
    if cc_toolchain:
        c = cc_common.create_compile_variables(
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            user_compile_flags = ctx.fragments.cpp.copts + ctx.fragments.cpp.conlyopts,
        )
        cxx = cc_common.create_compile_variables(
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            user_compile_flags = ctx.fragments.cpp.copts + ctx.fragments.cpp.cxxopts,
        )
    return struct(
        link = link,
        c = c,
        cxx = cxx,
        path_separator = ";" if "windows" in toolchain.exec_triple.str else ":",
    )

def _native_env(config, overlays = None, runfiles_dir = None):
    env = dict(linker.env(config.link))
    env["LDFLAGS"] = " ".join(_pwd_flags(linker.args(config.link), overlays, runfiles_dir))
    env["CFLAGS"] = ""
    env["CXXFLAGS"] = ""
    if config.c == None:
        return env

    # MSVC requires INCLUDE to be set.
    include = cc_common.get_environment_variables(
        feature_configuration = config.link.feature_configuration,
        action_name = ACTION_NAMES.c_compile,
        variables = config.c,
    ).get("INCLUDE")
    if include:
        env["INCLUDE"] = config.path_separator.join(_pwd_paths(include.split(config.path_separator)))

    # cc-rs uses these flags to determine the Apple deployment target.
    for key, action, variables in [
        ("CFLAGS", ACTION_NAMES.c_compile, config.c),
        ("CXXFLAGS", ACTION_NAMES.cpp_compile, config.cxx),
    ]:
        flags = cc_common.get_memory_inefficient_command_line(
            feature_configuration = config.link.feature_configuration,
            action_name = action,
            variables = variables,
        )
        if config.link.target_abi != "msvc":
            # gcc forwards only -fdebug-prefix-map to a separate assembler.
            flags = flags + ["-ffile-prefix-map=${pwd}=.", "-fdebug-prefix-map=${pwd}=."]
        env[key] = " ".join(_pwd_flags(flags, overlays, runfiles_dir))
    return env

def _native_assignments(request):
    # Re-expand each C++ action once for the keys still owned by the toolchain.
    values = _native_env(request.config)
    assignments = []
    for key, suffix in request.suffixes.items():
        tail = "".join([part.path if type(part) == "File" else part for part in suffix])
        assignments.append("--env=" + key + "=" + values[key] + tail)
    return assignments

# These get replaced with the non-hermetic values magically, and result in
# absolute paths, so they shouldn't have PWD prefixed.
# https://github.com/bazelbuild/apple_support/blob/20913e2a9ad4a00a1849a464b856d04b5cd3bdcb/lib/apple_support.bzl#L174-L198
_BAZEL_PATH_PLACEHOLDERS = [
    apple_support.path_placeholders.xcode(),
    apple_support.path_placeholders.sdkroot(),
]

def _should_prefix_pwd(path):
    if paths.is_absolute(path):
        return False

    if path.startswith("${pwd}"):
        return False

    for placeholder in _BAZEL_PATH_PLACEHOLDERS:
        if path.startswith(placeholder):
            return False

    return True

def _expects_space_separated_arg(flag):
    return not (flag.endswith("=") or flag.endswith(":"))

_CLANG_FORWARDING_FLAGS = ("-Xclang", "-Xpreprocessor")

def _prefix_pwd_to_flag(args, flag_variations):
    """Prefix execroot-relative paths for flags that support both concatenated and space-separated forms (unless it ends with `=` or `:`).

    Handles flags like:
    * `-L /path` (space-separated) or `-L/path` (concatenated).
    * `-LIBPATH /path` (space-separated) or `-LIBPATH/path` (concatenated) or `-LIBPATH=/path` or `-LIBPATH:/path`

    Args:
        args (list): List of tool arguments.
        flag_variations (list[str]): The flag variants to look for (e.g., ["-LIBPATH", "-L"], ["-B"], ["-isystem"], ["-resource-dir"]).

    Returns:
        list: The modified argument list with relative paths prefixed with ${pwd}.
    """
    flags = [(flag, _expects_space_separated_arg(flag)) for flag in sorted(flag_variations, key = len, reverse = True)]
    res = []
    prefix_next_arg = False
    for arg in args:
        # When expecting a path argument, skip Clang forwarding tokens and
        # map the next argument instead.
        # ex: -Xclang -internal-isystem -Xclang path
        # to: -Xclang -internal-isystem -Xclang ${pwd}/path
        if prefix_next_arg and arg in _CLANG_FORWARDING_FLAGS:
            res.append(arg)
            continue

        handled = False
        new_prefix_next_arg = False

        for flag, expects_space_separated_arg in flags:
            # Check for exact match first
            if arg == flag:
                if expects_space_separated_arg:
                    # Flag without '=' or ':': next arg might be space-separated path
                    new_prefix_next_arg = True

                res.append(arg)
                handled = True
                break

            # Check for concatenated form (flag with path)
            if arg.startswith(flag):
                path = arg[len(flag):].strip()

                if _should_prefix_pwd(path):
                    res.append("{}${{pwd}}/{}".format(flag, path))
                else:
                    res.append(arg)
                handled = True
                break

            # Check for space-separated form (only for flags without '=' or ':').
            # A leading '-' means the flag's value was omitted and this is
            # actually the next flag, not a path; leave it untouched.
            if expects_space_separated_arg and prefix_next_arg and not arg.strip().startswith("-") and _should_prefix_pwd(arg.strip()):
                res.append("${{pwd}}/{}".format(arg.strip()))
                handled = True
                break

        if not handled:
            res.append(arg)

        prefix_next_arg = new_prefix_next_arg

    return res

def _prefix_pwd_to_paths(args):
    """Prefix execroot-relative paths with ${pwd}.

    Handles plain path arguments without any associated flags.

    Args:
        args (list): List of path arguments.

    Returns:
        list: The modified argument list with relative paths prefixed with ${pwd}.
    """
    res = []
    for path in args:
        path = path.strip()
        if _should_prefix_pwd(path):
            res.append("${{pwd}}/{}".format(path))
        else:
            res.append(path)
    return res

def _pwd_flags_sysroot(args):
    """Prefix execroot-relative paths in --sysroot= arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["--sysroot=", "--sysroot", "-isysroot"])

def _pwd_flags_fsanitize_ignorelist(args):
    """Prefix execroot-relative paths in -fsanitize-ignorelist= arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-fsanitize-ignorelist="])

def _pwd_flags_isystem(args):
    """Prefix execroot-relative paths in -isystem-like arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-isystem", "-isystem-after", "-internal-isystem", "-internal-externc-isystem", "-cxx-isystem", "-stdlib++-isystem", "/imsvc"])

def _pwd_flags_L(args):
    """Prefix execroot-relative paths in -L arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-LIBPATH=", "-LIBPATH:", "-LIBPATH", "/LIBPATH:", "/LIBPATH", "-L"])

def _pwd_flags_B(args):
    """Prefix execroot-relative paths in -B arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-B"])

def _pwd_flags_compiler_response_file(args):
    """Prefix execroot-relative compiler response file paths with ${pwd}."""

    # Only the path *to* the response file is fixed. Its contents are left untouched
    # and won't be resolved by the compiler if they contain execroot-relative paths.
    # Fixing its content requires reading the file at exec time from cargo_build_script_runner/bin.rs.
    return _prefix_pwd_to_flag(args, ["@"])

def _pwd_flags_resource_dir(args):
    """Prefix execroot-relative paths in -resource-dir arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-resource-dir=", "-resource-dir"])

def _pwd_flags_imacros(args):
    """Prefix execroot-relative paths in -imacros arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-imacros"])

def _pwd_flags_vfsoverlay(args):
    """Prefix execroot-relative paths in VFS overlay arguments with ${pwd}."""
    return _prefix_pwd_to_flag(args, ["-ivfsoverlay", "-vfsoverlay=", "-vfsoverlay", "/vfsoverlay:", "/vfsoverlay"])

_DIRECT_LIB_EXTENSIONS = (".a", ".o", ".so", ".dylib")

def _pwd_flags_direct_libs(args):
    """Prefix execroot-relative object/library file arguments with ${pwd}.

    Handles bare object and library file paths passed directly to the linker
    without any associated flag (e.g. a positional path to
    libclang_rt.builtins.a, or a positional .o/.so/.dylib). These are emitted
    by some cc toolchains (e.g. hermetic LLVM passing the compiler-rt builtins
    archive as a positional input) and would otherwise stay execroot-relative
    and fail to resolve from the build script's working directory.

    Args:
        args (list): List of tool arguments.

    Returns:
        list: The modified argument list with relative object/library file
            paths prefixed with ${pwd}.
    """
    res = []
    for arg in args:
        if not arg.startswith("-") and _should_prefix_pwd(arg) and arg.endswith(_DIRECT_LIB_EXTENSIONS):
            res.append("${{pwd}}/{}".format(arg))
        else:
            res.append(arg)
    return res

def _pwd_paths(args):
    """Prefix execroot-relative paths with ${pwd}."""
    return _prefix_pwd_to_paths(args)

_PWD_FLAG_PASSES = [
    _pwd_flags_sysroot,
    _pwd_flags_resource_dir,
    _pwd_flags_B,
    _pwd_flags_L,
    _pwd_flags_compiler_response_file,
    _pwd_flags_isystem,
    _pwd_flags_fsanitize_ignorelist,
    _pwd_flags_imacros,
    _pwd_flags_vfsoverlay,
    _pwd_flags_direct_libs,
]

def _rebase_json_vfs_flags(args, overlays, runfiles_dir):
    """Copy JSON overlays at execution time before changing the working directory."""
    result = []
    expect_path = False
    for arg in args:
        if expect_path and arg in _CLANG_FORWARDING_FLAGS:
            result.append(arg)
            continue
        prefix = None
        if expect_path:
            prefix = ""
        else:
            for flag in ["-ivfsoverlay", "-vfsoverlay=", "-vfsoverlay", "/vfsoverlay:", "/vfsoverlay"]:
                if arg == flag and not flag.endswith(("=", ":")):
                    expect_path = True
                    break
                if arg.startswith(flag) and len(arg) > len(flag):
                    prefix = flag
                    break
        if prefix != None:
            source = arg[len(prefix):]
            if source not in overlays:
                overlays[source] = "${{pwd}}/{}/.rules_rust_vfs_{}.json".format(runfiles_dir, len(overlays))
            result.append(prefix + overlays[source])
            expect_path = False
        else:
            result.append(arg)
    return result

def _pwd_flags(args, overlays = None, runfiles_dir = None):
    clang_cl_prefix = "/clang:"
    clang_cl_wrapped = [arg.startswith(clang_cl_prefix) for arg in args]
    args = [arg[len(clang_cl_prefix):] if clang_cl_wrapped[i] else arg for i, arg in enumerate(args)]

    for pwd_flags_pass in _PWD_FLAG_PASSES:
        args = pwd_flags_pass(args)

    if overlays != None:
        args = _rebase_json_vfs_flags(args, overlays, runfiles_dir)

    return [clang_cl_prefix + arg if clang_cl_wrapped[i] else arg for i, arg in enumerate(args)]

def _feature_enabled(ctx, feature_name, default = False):
    """Check if a feature is enabled.

    If the feature is explicitly enabled or disabled, return accordingly.

    In the case where the feature is not explicitly enabled or disabled, return the default value.

    Args:
        ctx: The context object.
        feature_name: The name of the feature.
        default: The default value to return if the feature is not explicitly enabled or disabled.

    Returns:
        Boolean defining whether the feature is enabled.
    """
    if feature_name in ctx.disabled_features:
        return False

    if feature_name in ctx.features:
        return True

    return default

def _resolve_tristate(attr_value, default_flag_target):
    """Resolve a tri-state `int` attribute (`-1`/`0`/`1`) to a `bool`.

    `-1` defers to the `BuildSettingInfo` on `default_flag_target`; any other
    value is treated as truthy/falsy directly.

    Args:
        attr_value (int): The tri-state attribute value (`-1`, `0`, or `1`).
        default_flag_target (Target): The `bool_flag` target providing the
            default when `attr_value` is `-1`.

    Returns:
        bool: The resolved value.
    """
    if attr_value == -1:
        return default_flag_target[BuildSettingInfo].value
    return bool(attr_value)

def _manifest_rlocation_prefix(workspace_name, package):
    if package:
        return "{}/{}".format(workspace_name, package)

    return workspace_name

def _rlocationpath(file, workspace_name):
    if file.short_path.startswith("../"):
        return file.short_path[len("../"):]

    return "{}/{}".format(workspace_name, file.short_path)

def _manifest_dir_rlocationpath(rlocationpath, manifest_rlocation_prefix):
    prefix = manifest_rlocation_prefix + "/"
    if rlocationpath == manifest_rlocation_prefix:
        return _CARGO_MANIFEST_DIR
    if rlocationpath.startswith(prefix):
        return paths.join(_CARGO_MANIFEST_DIR, rlocationpath[len(prefix):])

    return None

def _build_script_output_prefix(ctx):
    # A crate and one of its proc macros can depend on the same build script.
    # Distinguish their trees and cdylib argument files after stripping so
    # the wrapper binds each file to the right OUT_DIR.
    role = ".exec" if ctx.attr.encode_directive_paths and ctx.configuration.is_tool_configuration() else ""
    return ctx.label.name + role

def _create_runfiles_dir(
        ctx,
        script,
        data_runfiles,
        retain_list,
        workspace_name,
        manifest_rlocation_prefix):
    """Create a runfiles directory to represent `CARGO_MANIFEST_DIR`.

    Merges runfiles from both the script binary and the data runfiles target,
    filtering out the fake executable from the data runfiles.

    Due to the inability to forcibly generate runfiles directories for use as inputs
    to actions, this function creates a custom runfiles directory that can more
    consistently be relied upon as an input. For more details see:
    https://github.com/bazelbuild/bazel/issues/15486

    Args:
        ctx (ctx): The rule's context object
        script (Target): The build script binary target.
        data_runfiles (Target): The `cargo_build_script_runfiles` target providing data files.
        retain_list (list): A list of strings to keep in generated runfiles directories.
        workspace_name (str): The runfiles workspace name for the current repository.
        manifest_rlocation_prefix (str): The current package's runfiles path prefix.

    Returns:
        Tuple[File, Depset[File], Args]:
            - The output directory to be created.
            - Runfile inputs needed by the action.
            - The args required to create the directory.
    """
    runfiles_dir = ctx.actions.declare_directory(_build_script_output_prefix(ctx) + ".crf")

    fake_exe = ctx.executable.data_runfiles

    def _runfiles_map(file):
        if file == fake_exe:
            return None
        rlocationpath = _rlocationpath(file, workspace_name)
        manifest_path = _manifest_dir_rlocationpath(rlocationpath, manifest_rlocation_prefix)
        if not manifest_path:
            return "{}={}".format(file.path, rlocationpath)

        return "{}={}".format(file.path, manifest_path)

    script_rf = script[DefaultInfo].default_runfiles
    data_rf = data_runfiles[DefaultInfo].default_runfiles

    all_runfiles_files = depset(transitive = [script_rf.files, data_rf.files])

    args = ctx.actions.args()
    args.use_param_file("--cargo_manifest_args=@%s", use_always = True)
    args.add_all([runfiles_dir], expand_directories = False)
    args.add(",".join(retain_list))
    args.add_all(all_runfiles_files, map_each = _runfiles_map, allow_closure = True)

    return runfiles_dir, all_runfiles_files, args

def _get_dirname(file):
    return file.dirname

def _env_path(source, format = "%s", map_each = None):
    """Keep the File or tool selection until Bazel expands the runner's arguments."""
    return struct(source = source, format = format, map_each = map_each)

def _build_script_env_locations(ctx, data, known_variables, expanded, toolchain, cargo, output_root):
    """Return generated location tokens by key, or None to keep configured paths."""

    # A caller's toolchains may have supplied different Make variables. Only
    # bind the selected tools when their exact paths match the substitution.
    tools = {"RUSTC": toolchain.rustc, "RUSTDOC": toolchain.rust_doc, "CARGO": cargo.cargo}
    variable_files = {}
    for name, path in known_variables.items():
        file = tools.get(name)
        if file and file.path == path:
            variable_files[name] = file

    expander = location_expansion.make(ctx, data, known_variables, variable_files)
    locations = {}
    for key, value in ctx.attr.build_script_env.items():
        if "$(" not in value:
            continue
        tokens = expander.tokens(value)

        # Implicit Make variables such as $(RUST_SYSROOT) need not appear in
        # known_variables. Only File tokens can follow the action's layout.
        if tokens == None or any([type(t) == "string" and output_root in t.replace("\\", "/") for t in tokens]):
            return None
        configured = location_expansion.generated_value(tokens)
        if configured == None:
            continue
        if configured != expanded[key]:
            return None
        locations[key] = tokens
    return locations

_NATIVE_TOOLS = ["CC", "CXX", "AR", "LD"]

def _cc_tool_path(tool):
    return cc_common.get_tool_for_action(
        feature_configuration = tool.feature_configuration,
        action_name = tool.action_name,
    )

def _cc_tool(feature_configuration, action_name, output_root, path = None):
    tool = struct(feature_configuration = feature_configuration, action_name = action_name)
    if path == None:
        path = _cc_tool_path(tool)

    # Resolve generated tools with the runner's path mapper. Searching all_files
    # would flatten the toolchain for every script and miss tools inside trees.
    if path.startswith(output_root):
        return _env_path(tool, map_each = _cc_tool_path)
    return path

def _native_paths_supported(env, native_env, output_root):
    # Keep configured paths for values the C++ getters cannot re-expand.
    keys = _NATIVE_TOOLS + ["INCLUDE", "RULES_RUST_JSON_VFS_OVERLAYS"]
    for key in keys + list(native_env):
        value = env.get(key)
        if type(value) == "string" and output_root in value.replace("\\", "/"):
            return False
    return True

def _cargo_build_script_impl(ctx):
    """The implementation for the `cargo_build_script` rule.

    Args:
        ctx (ctx): The rules context object

    Returns:
        list: A list containing a BuildInfo provider
    """
    script = ctx.executable.script
    script_target = ctx.attr.script[0] if type(ctx.attr.script) == "list" else ctx.attr.script
    toolchain = find_toolchain(ctx)
    prefix = _build_script_output_prefix(ctx)
    out_dir = ctx.actions.declare_directory(prefix + ".out_dir")
    env_out = ctx.actions.declare_file(ctx.label.name + ".env")
    dep_env_out = ctx.actions.declare_file(ctx.label.name + ".depenv")
    flags_out = ctx.actions.declare_file(ctx.label.name + ".flags")
    link_flags = ctx.actions.declare_file(ctx.label.name + ".linkflags")
    link_search_paths = ctx.actions.declare_file(ctx.label.name + ".linksearchpaths")  # rustc-link-search, propagated from transitive dependencies
    cdylib_link_flags = ctx.actions.declare_file(prefix + ".cdyliblinkflags")  # rustc-cdylib-link-arg, applied to cdylib crates (incl. transitively)
    bin_link_flags = ctx.actions.declare_file(ctx.label.name + ".binlinkflags")  # rustc-link-arg-bins, applied to binary crates
    compilation_mode_opt_level = get_compilation_mode_opts(ctx, toolchain).opt_level

    script_data = []
    for target in ctx.attr.data:
        script_data.append(target[DefaultInfo].files)
        script_data.append(target[DefaultInfo].default_runfiles.files)

    script_tools = []
    for target in ctx.attr.tools:
        script_tools.append(target[DefaultInfo].files)
        script_tools.append(target[DefaultInfo].default_runfiles.files)

    workspace_name = ctx.label.workspace_name
    if not workspace_name:
        workspace_name = ctx.workspace_name

    extra_output = []

    # Relying on runfiles directories is unreliable when passing data to
    # dependent actions. Instead, an explicit directory should be created
    # until more reliable functionality is implemented in Bazel:
    # https://github.com/bazelbuild/bazel/issues/15486
    retain_list = ctx.attr._cargo_manifest_dir_filename_suffixes_to_retain[BuildSettingInfo].value
    runfiles_dir, runfiles_inputs, runfiles_args = _create_runfiles_dir(
        ctx = ctx,
        script = script_target,
        data_runfiles = ctx.attr.data_runfiles,
        retain_list = retain_list,
        workspace_name = workspace_name,
        manifest_rlocation_prefix = _manifest_rlocation_prefix(workspace_name, ctx.label.package),
    )

    pkg_name = ctx.attr.pkg_name
    if pkg_name == "":
        pkg_name = name_to_pkg_name(ctx.label.name)

    cargo = find_cargo(ctx, toolchain)
    mismatch = cargo_version_mismatch(cargo.toolchain, toolchain)
    if mismatch:
        fail("{}: {}".format(ctx.label, mismatch))
    toolchain_tools = [toolchain.compile_files, cargo.files]

    env = {}

    use_default_shell_env = _resolve_tristate(
        ctx.attr.use_default_shell_env,
        ctx.attr._default_use_default_shell_env,
    )

    # If enabled, start with the default shell env, which contains any --action_env
    # settings passed in on the command line and defaults like $PATH.
    if use_default_shell_env:
        env.update(ctx.configuration.default_shell_env)

    if cargo.cargo:
        env["CARGO"] = _env_path(cargo.cargo, "${pwd}/%s")

    if toolchain.rust_doc:
        env["RUSTDOC"] = _env_path(toolchain.rust_doc, "${pwd}/%s")
        toolchain_tools.append(depset([toolchain.rust_doc], transitive = [toolchain.rustdoc_runfiles]))

    env.update({
        "CARGO_CRATE_NAME": name_to_crate_name(pkg_name),
        "CARGO_MANIFEST_DIR": _env_path(runfiles_dir, "%s/" + _CARGO_MANIFEST_DIR),
        "CARGO_PKG_NAME": pkg_name,
        "HOST": toolchain.exec_triple.str,
        "NUM_JOBS": "1",
        "OPT_LEVEL": compilation_mode_opt_level,
        "RUSTC": _env_path(toolchain.rustc),
        "TARGET": _env_path(toolchain.target_json) if toolchain.target_json else toolchain.target_flag_value,
        # OUT_DIR is set by the runner itself, rather than on the action.
    })

    # This isn't exactly right, but Bazel doesn't have exact views of "debug" and "release", so...
    env.update({
        "DEBUG": {"dbg": "true", "fastbuild": "true", "opt": "false"}.get(ctx.var["COMPILATION_MODE"], "true"),
        "PROFILE": {"dbg": "debug", "fastbuild": "debug", "opt": "release"}.get(ctx.var["COMPILATION_MODE"], "unknown"),
    })

    if ctx.attr.version:
        version = ctx.attr.version.split("+")[0].split(".")
        patch = version[2].split("-") if len(version) > 2 else [""]
        env["CARGO_PKG_VERSION_MAJOR"] = version[0]
        env["CARGO_PKG_VERSION_MINOR"] = version[1] if len(version) > 1 else ""
        env["CARGO_PKG_VERSION_PATCH"] = patch[0]
        env["CARGO_PKG_VERSION_PRE"] = patch[1] if len(patch) > 1 else ""
        env["CARGO_PKG_VERSION"] = ctx.attr.version

    use_cc_toolchain = _resolve_tristate(
        ctx.attr.use_cc_toolchain,
        ctx.attr._default_use_cc_toolchain,
    )

    # Pull in env vars which may be required for the cc_toolchain to work (e.g. on OSX, the SDK version).
    # We hope that the linker env is sufficient for the whole cc_toolchain.
    if use_cc_toolchain:
        cc_toolchain, feature_configuration = find_cc_toolchain(ctx, extra_unsupported_features = ["fdo_instrument"])
    else:
        cc_toolchain, feature_configuration = None, None

    # Explicit opt-in: arbitrary YAML is not parsed by the JSON adapter.
    vfs_overlays = {} if _feature_enabled(ctx, "cargo-rebase-json-vfs-overlays") else None
    output_root = ctx.bin_dir.path.partition("/")[0] + "/"
    config = _native_config(ctx, toolchain, cc_toolchain, feature_configuration)
    native_env = _native_env(config, vfs_overlays, runfiles_dir.path)
    env.update(native_env)

    # Only the toolchain can mark generated operands with %{path:...}.
    # Leave raw user flags and JSON overlay contents on configured paths.
    if ctx.attr.encode_directive_paths and not vfs_overlays:
        cpp = ctx.fragments.cpp
        raw_flags = cpp.copts + cpp.conlyopts + cpp.cxxopts + cpp.linkopts
        if not any([output_root in f.replace("\\", "/") for f in raw_flags]):
            for key, value in native_env.items():
                if output_root in value.replace("\\", "/"):
                    # Recompute the prefix in Args unless a later override wins.
                    env[key] = struct(suffix = [])

    if config.link.rust_linker:
        env["LD"] = _env_path(config.link.rust_linker)
    else:
        env["LD"] = _cc_tool(feature_configuration, config.link.action_name, output_root)
    env["ARFLAGS"] = ""
    if cc_toolchain:
        toolchain_tools.append(cc_toolchain.all_files)

        env["CC"] = _cc_tool(feature_configuration, ACTION_NAMES.c_compile, output_root)
        env["CXX"] = _cc_tool(feature_configuration, ACTION_NAMES.cpp_compile, output_root)
        ar = cc_common.get_tool_for_action(
            feature_configuration = feature_configuration,
            action_name = ACTION_NAMES.cpp_link_static_library,
        )

        if paths.basename(ar or cc_toolchain.ar_executable).find("libtool") != -1:
            # cc-rs passes cq and s, and llvm-ar enables deterministic archives by default.
            # Empty ARFLAGS provides the rcsD behavior used by @llvm's C++ toolchain
            # without passing a second archive operation to llvm-ar.
            llvm_ar = ctx.file._llvm_ar
            env["AR"] = llvm_ar.path if llvm_ar.is_source else _env_path(llvm_ar)
            env["ARFLAGS"] = ""
            toolchain_tools.append(ctx.attr._llvm_ar[DefaultInfo].files)
        elif ar:
            env["AR"] = _cc_tool(feature_configuration, ACTION_NAMES.cpp_link_static_library, output_root, ar)
        else:
            # Legacy toolchains can supply an archiver without an action config.
            env["AR"] = cc_toolchain.ar_executable

        # It may be tempting to forward ARFLAGS, but cc-rs is opinionated enough
        # that doing so is more likely to hurt than help. If you need to change
        # ARFLAGS, make changes to cc-rs.

    if vfs_overlays:
        env["RULES_RUST_JSON_VFS_OVERLAYS"] = json.encode({
            source.removeprefix("${pwd}/"): destination.removeprefix("${pwd}/")
            for source, destination in vfs_overlays.items()
        })

    # Bazel formats the sysroot path at execution time. Escape literal percent
    # signs in user flags so only the sysroot is a format placeholder.
    # https://github.com/rust-lang/cargo/issues/9600
    env["CARGO_ENCODED_RUSTFLAGS"] = _env_path(
        toolchain.sysroot_anchor,
        "\\x1f".join([
            "--sysroot=${pwd}/%s",
            # Keep build scripts from baking the exec root into their output.
            "--remap-path-prefix=${pwd}=.",
        ] + [flag.replace("%", "%%") for flag in ctx.attr.rustc_flags]),
        map_each = _get_dirname,
    )

    for f in ctx.attr.crate_features:
        env["CARGO_FEATURE_" + f.upper().replace("-", "_")] = "1"

    links = ctx.attr.links or ""
    if links:
        env["CARGO_MANIFEST_LINKS"] = links

    # Add environment variables from the Rust toolchain.
    env.update(toolchain.env)
    native_safe = _native_paths_supported(env, native_env, output_root)

    known_variables = {}

    # Gather data from the `toolchains` attribute.
    for target in ctx.attr.toolchains:
        if DefaultInfo in target:
            toolchain_tools.extend([
                target[DefaultInfo].files,
                target[DefaultInfo].default_runfiles.files,
            ])
        if platform_common.ToolchainInfo in target:
            all_files = getattr(target[platform_common.ToolchainInfo], "all_files", depset([]))
            if type(all_files) == "list":
                all_files = depset(all_files)
            toolchain_tools.append(all_files)
        if platform_common.TemplateVariableInfo in target:
            variables = getattr(target[platform_common.TemplateVariableInfo], "variables", depset([]))
            known_variables.update(variables)

    data_labels = {str(t.label): True for t in ctx.attr.data}
    for t in ctx.attr.tools:
        if str(t.label) in data_labels:
            fail("Tool {} also appears in data. tools and data must not overlap.".format(t.label))

    env_locations = {}
    if ctx.attr.build_script_env:
        _fail_on_rlocationpath_env(ctx.attr.build_script_env)
        data = deduplicate(ctx.attr.data + getattr(ctx.attr, "compile_data", []) + ctx.attr.tools)
        expanded = expand_dict_value_locations(ctx, ctx.attr.build_script_env, data, known_variables)
        env_locations = _build_script_env_locations(ctx, data, known_variables, expanded, toolchain, cargo, output_root)
        if env_locations:
            expanded.update(env_locations)
        _merge_env_dict(env, expanded)

    tools = depset(
        direct = [
            ctx.executable._cargo_build_script_runner,
        ] + ([toolchain.target_json] if toolchain.target_json else []),
        transitive = script_data + script_tools + toolchain_tools,
    )

    # dep_env_file contains additional environment variables coming from
    # direct dependency sys-crates' build scripts. These need to be made
    # available to the current crate build script.
    # See https://doc.rust-lang.org/cargo/reference/build-scripts.html#-sys-packages
    # for details.
    args = ctx.actions.args()

    # Query this configuration, not the build-script executable or an assumed
    # consumer crate type. Executable rustc_flags may reference compile-only data.
    if toolchain._toolchain_generated_sysroot:
        args.add_all(
            [toolchain.sysroot_anchor],
            map_each = _get_dirname,
            format_each = "--target_rustc_flag=--sysroot=%s",
        )
    query_flags = collect_cfg_query_rustc_flags(ctx, toolchain)
    args.add_all(query_flags, format_each = "--target_rustc_flag=%s")
    args.add(script, format = "--script=%s")
    args.add(links, format = "--links=%s")
    args.add_all([out_dir], format_each = "--out_dir=%s", expand_directories = False)
    args.add(env_out, format = "--env_out=%s")
    args.add(flags_out, format = "--flags_out=%s")
    args.add(link_flags, format = "--link_flags=%s")

    # Replace a required output argument so an older runner cannot silently
    # ignore the check while we omit both files from BuildInfo.
    allow_transitive_path_mapping = ctx.attr.allow_transitive_path_mapping
    args.add(
        link_search_paths,
        format = "--assert_no_transitive_link_flags=%s" if allow_transitive_path_mapping else "--link_search_paths=%s",
    )
    args.add(cdylib_link_flags, format = "--cdylib_link_flags=%s")
    args.add(bin_link_flags, format = "--bin_link_flags=%s")
    args.add(dep_env_out, format = "--dep_env_out=%s")

    if ctx.attr.allow_build_script_to_detect_nonhermetic_paths:
        args.add("--allow_build_script_to_detect_nonhermetic_paths")
    output_groups = {
        "out_dir": depset([out_dir]),
    }

    debug_std_streams_output_group = ctx.attr._debug_std_streams_output_group[BuildSettingInfo].value
    if debug_std_streams_output_group:
        debug_stdout = ctx.actions.declare_file(ctx.label.name + ".stdout.log")
        debug_stderr = ctx.actions.declare_file(ctx.label.name + ".stderr.log")
        args.add(debug_stdout, format = "--stdout=%s")
        args.add(debug_stderr, format = "--stderr=%s")
        extra_output.append(debug_stdout)
        extra_output.append(debug_stderr)
        output_groups["streams"] = depset([debug_stdout, debug_stderr])

    build_script_inputs = []

    build_script_inputs.extend(ctx.files.build_script_env_files)
    args.add_all(ctx.files.build_script_env_files, format_each = "--input_dep_env_path=%s")

    build_script_data = depset(transitive = script_data)
    data_roots = []

    # The runner can retain files from data trees and tool runfiles whose
    # children are unknown at analysis time. Bind the manifest directory
    # itself without expanding either set or adding compiler inputs.
    if ctx.attr.encode_directive_paths and retain_list:
        data_roots.append(runfiles_dir)

    # A configured runner can still emit portable paths. An explicit opt-out
    # also covers paths hidden in encoded DEP_* values, so propagate it to readers.
    directive_paths_are_portable = (
        ctx.attr.encode_directive_paths and
        env_locations != None and
        "no-rust-path-mapping" not in ctx.attr.tags
    )
    data_supports_path_mapping = True
    has_generated_files = False
    if ctx.attr.encode_directive_paths and build_script_data:
        # An individual generated file exposed by a location or DEP_* may
        # escape through rustc-env or the search path of its parent. Keep
        # these scripts configured. Indexing every file would grow downstream
        # arguments even for scalar metadata. Prefer OUT_DIR or a tree in data.
        exposed = {t: None for tokens in (env_locations or {}).values() for t in tokens if type(t) == "File"}
        for f in build_script_data.to_list():
            if f.is_source:
                continue
            if f.is_directory:
                data_roots.append(f)
            else:
                has_generated_files = True
                if f in exposed:
                    directive_paths_are_portable = False

    # A script can forward a path from DEP_* without ever opening it. Keep
    # its identity with the output records, without adding it to data.
    roots = {f: None for f in data_roots}
    file_roots = {}
    for dep in ctx.attr.link_deps:
        if rust_common.dep_info in dep and dep[rust_common.dep_info].dep_env:
            dep_env_file = dep[rust_common.dep_info].dep_env
            args.add(dep_env_file, format = "--input_dep_env_path=%s")
            build_script_inputs.append(dep_env_file)

            # Match the exact File, including its configuration. Keep each
            # directory with the file it belongs to in link_deps order.
            owners = {}
            for dep_build_info in dep[rust_common.dep_info].transitive_build_infos.to_list():
                if dep_build_info.out_dir:
                    build_script_inputs.append(dep_build_info.out_dir)
                if getattr(dep_build_info, "dep_env", None) != dep_env_file:
                    continue

                # DEP_* can become a link search path without the forwarding
                # script having the corresponding file in its own data.
                if not getattr(dep_build_info, "directive_paths_are_portable", False):
                    directive_paths_are_portable = False
                if dep_build_info.out_dir:
                    owners[dep_build_info.out_dir] = None

                # The producer may export an individual file also present in
                # this script's data. Do not flatten its runfiles to check.
                if has_generated_files and getattr(dep_build_info, "build_script_data", None):
                    data_supports_path_mapping = False
                incoming = getattr(dep_build_info, "directive_path_roots", ())
                if incoming:
                    file_roots[(dep_env_file, incoming)] = None
                    for f in incoming:
                        roots[f] = None
            if ctx.attr.encode_directive_paths:
                roots.update(owners)
            args.add_all(owners.keys(), format_each = "--input_dep_env_out_dir=%s", expand_directories = False)

    for dep_build_info in script_target[DepInfo].transitive_build_infos.to_list():
        build_script_inputs.append(dep_build_info.out_dir)

    experimental_symlink_execroot = ctx.attr._experimental_symlink_execroot[BuildSettingInfo].value or \
                                    _feature_enabled(ctx, "symlink-exec-root")

    if experimental_symlink_execroot:
        env["RULES_RUST_SYMLINK_EXEC_ROOT"] = "1"

    out_dir_volatile_basenames = ctx.attr._out_dir_volatile_file_basenames[BuildSettingInfo].value
    if out_dir_volatile_basenames:
        env["RULES_RUST_OUT_DIR_VOLATILE_BASENAMES"] = ":".join(out_dir_volatile_basenames)

    emit_warnings_setting = ctx.attr._emit_build_script_warnings[BuildSettingInfo].value
    if emit_warnings_setting == "on":
        emit_warnings = True
    elif emit_warnings_setting == "off":
        emit_warnings = False
    else:
        emit_warnings = ctx.attr.emit_warnings
    if not emit_warnings:
        env["RULES_RUST_SUPPRESS_BUILD_SCRIPT_WARNINGS"] = "1"

    inputs = depset(build_script_inputs, transitive = [runfiles_inputs])
    outputs = [
        out_dir,
        env_out,
        flags_out,
        link_flags,
        link_search_paths,
        cdylib_link_flags,
        bin_link_flags,
        dep_env_out,
        runfiles_dir,
    ] + extra_output
    directive_path_roots = ()
    if roots:
        # Use the same ID for decoding and re-encoding a directory, even if
        # the script sees its configured path because the input is absent.
        ordered = tuple(sorted(roots, key = lambda f: (f.short_path, f.path)))
        slots = {}
        for i, f in enumerate(ordered):
            # Two configurations of a tree can map to one path even when
            # their contents match. The writer must still select the right slot.
            if i and f.short_path == ordered[i - 1].short_path:
                data_supports_path_mapping = False
            slots[f] = str(i)
        for dep_env_file, incoming in file_roots:
            args.add("--cargo-file-roots", dep_env_file)
            args.add(",".join([slots[f] for f in incoming]))

        # Decode incoming references regardless of this configuration.
        # Under strip, encode our outputs even if this action falls back.
        if ctx.attr.encode_directive_paths:
            directive_path_roots = ordered
            args.add("--encode_directive_paths")
        bind_cargo_roots(
            args,
            slots,
            build_script_inputs + data_roots,
            depset([script], transitive = [inputs, tools]),
            outputs,
        )

    # Toolchain and build_script_env overrides have already replaced defaults.
    # A user flag suffix can itself contain generated locations.
    action_env = {}
    native_suffixes = {}
    for key, value in env.items():
        if type(value) == "string":
            action_env[key] = value
        elif type(value) == "list":
            args.add_joined(["--env=" + key + "="] + value, join_with = "", expand_directories = False)
        elif hasattr(value, "suffix"):
            native_suffixes[key] = value.suffix
        else:
            args.add_all(
                [value.source],
                map_each = value.map_each,
                format_each = "--env=" + key + "=" + value.format,
                expand_directories = False,
            )

    if native_suffixes:
        args.add_all([struct(config = config, suffixes = native_suffixes)], map_each = _native_assignments)

    # A DEP_* value can pass through several scripts before one opens
    # the file. Each runner needs the same guarantee as its consumers.
    supports_path_mapping = (
        directive_paths_are_portable and
        data_supports_path_mapping and
        native_safe and
        not has_generated_rustc_flags(query_flags, toolchain)
    )
    if supports_path_mapping:
        # Mapping can reorder the sources of a manifest entry. Only the
        # runner sees every destination after tree artifacts are expanded.
        args.add("--require_unique_manifest_paths")
    ctx.actions.run(
        executable = ctx.executable._cargo_build_script_runner,
        arguments = [args, runfiles_args],
        outputs = outputs,
        tools = [
            script_target[DefaultInfo].files_to_run,
            tools,
        ],
        inputs = inputs,
        mnemonic = "CargoBuildScriptRun",
        execution_requirements = {"supports-path-mapping": ""} if supports_path_mapping else {},
        progress_message = "Running Cargo build script %{label}",
        env = action_env,
        toolchain = None,
        use_default_shell_env = use_default_shell_env,
    )

    return [
        # Although this isn't used anywhere, without this, `bazel build`'ing
        # the cargo_build_script label won't actually run the build script
        # since bazel is lazy.
        DefaultInfo(files = depset([out_dir])),
        BuildInfo(
            out_dir = out_dir,
            rustc_env = env_out,
            dep_env = dep_env_out,
            flags = flags_out,
            linker_flags = link_flags,
            link_search_paths = None if allow_transitive_path_mapping else link_search_paths,
            bin_link_flags = bin_link_flags,
            cdylib_link_flags = None if allow_transitive_path_mapping else cdylib_link_flags,
            build_script_data = build_script_data,
            directive_path_roots = directive_path_roots,
            directive_paths_are_portable = directive_paths_are_portable,
            compile_data = depset([runfiles_dir] + extra_output),
        ),
        OutputGroupInfo(
            **output_groups
        ),
    ]

_COMPILATION_MODE = "//command_line_option:compilation_mode"

def _cargo_build_script_compilation_mode_transition_impl(_settings, attr):
    return {
        _COMPILATION_MODE: attr.target_compilation_mode,
    }

_cargo_build_script_compilation_mode_transition = transition(
    implementation = _cargo_build_script_compilation_mode_transition_impl,
    inputs = [],
    outputs = [_COMPILATION_MODE],
)

def _get_cargo_build_script_cfg():
    build_script_cfg = config.exec()
    if hasattr(build_script_cfg, "and_then"):
        build_script_cfg = build_script_cfg.and_then(_cargo_build_script_compilation_mode_transition)
    return build_script_cfg

_cargo_build_script_cfg = _get_cargo_build_script_cfg()

cargo_build_script = rule(
    doc = (
        "A rule for running a crate's `build.rs` files to generate build information " +
        "which is then used to determine how to compile said crate."
    ),
    implementation = _cargo_build_script_impl,
    attrs = {
        "allow_build_script_to_detect_nonhermetic_paths": attr.bool(
            default = False,
            doc = "Allow build scripts to emit absolute host-system paths in rustc-link-search, rustc-env, or metadata directives.",
        ),
        "allow_transitive_path_mapping": attr.bool(
            default = False,
            doc = dedent("""\
                Promise that downstream crates can safely read outputs in a different path
                layout, including during macro expansion. The runner rejects exported link
                searches and cdylib link arguments. Direct metadata keeps its usual checks.
            """),
        ),
        "build_script_env": attr.string_dict(
            doc = "Environment variables for build scripts.",
        ),
        "build_script_env_files": attr.label_list(
            doc = dedent("""\
                Files containing additional environment variables to set for rustc.

                These files should  contain a single variable per line, of format
                `NAME=value`, and newlines may be included in a value by ending a
                line with a trailing back-slash (`\\\\`).

                The order that these files will be processed is unspecified, so
                multiple definitions of a particular variable are discouraged.

                Note that the variables here are subject to
                [workspace status](https://docs.bazel.build/versions/main/user-manual.html#workspace_status)
                stamping should the `stamp` attribute be enabled. Stamp variables
                should be wrapped in brackets in order to be resolved. E.g.
                `NAME={WORKSPACE_STATUS_VARIABLE}`.
            """),
            allow_files = True,
        ),
        "crate_features": attr.string_list(
            doc = "The list of rust features that the build script should consider activated.",
        ),
        "data": attr.label_list(
            doc = "Data required by the build script.",
            allow_files = True,
        ),
        "data_runfiles": attr.label(
            doc = "The runfiles target providing data file runfiles for the build script.",
            mandatory = True,
            cfg = "target",
            executable = True,
        ),
        "emit_warnings": attr.bool(
            doc = dedent("""\
                Whether to forward `cargo::warning=` lines from the build script to stderr.

                Honored only when `--@rules_rust//cargo/settings:emit_build_script_warnings`
                is `auto` (the default). Setting the flag to `on` or `off` overrides
                this attribute for every target.
            """),
            default = True,
        ),
        "encode_directive_paths": attr.bool(
            doc = "Encode generated directory references in Cargo link searches, rustc-env and dependency metadata.",
        ),
        "link_deps": attr.label_list(
            doc = dedent("""\
                The subset of the Rust (normal) dependencies of the crate that
                have the links attribute and therefore provide environment
                variables to this build script.
            """),
        ),
        "links": attr.string(
            doc = "The name of the native library this crate links against.",
        ),
        "pkg_name": attr.string(
            doc = "The name of package being compiled, if not derived from `name`.",
        ),
        "rustc_flags": attr.string_list(
            doc = dedent("""\
                List of compiler flags passed to `rustc`.

                These strings are subject to Make variable expansion for predefined
                source/output path variables like `$location`, `$execpath`, and
                `$rootpath`. This expansion is useful if you wish to pass a generated
                file of arguments to rustc: `@$(location //package:target)`.
            """),
        ),
        "script": attr.label(
            doc = "The `rust_binary` build script target to run.",
            executable = True,
            mandatory = True,
            cfg = _cargo_build_script_cfg,
            providers = [rust_common.crate_info, DepInfo],
        ),
        "tools": attr.label_list(
            doc = "Tools required by the build script.",
            allow_files = True,
            cfg = "exec",
        ),
        "target_compilation_mode": attr.string(
            doc = "The parent target's compilation mode.",
            mandatory = True,
            values = ["dbg", "fastbuild", "opt"],
        ),
        "use_cc_toolchain": attr.int(
            doc = dedent("""\
                Whether or not to pull in the resolved `cc_toolchain` when
                running the build script.

                When enabled, the resolved `cc_toolchain`'s `all_files` are
                added to the action inputs and the `CC`, `CXX`, `AR`,
                `CFLAGS`, `CXXFLAGS`, `LDFLAGS`, and `INCLUDE` environment
                variables are populated from that toolchain (matching Cargo's
                normal behavior).

                When disabled, the `cc_toolchain` is not requested for the
                build script action. This can significantly shrink the input
                trees of `cargo_build_script` actions (particularly with
                hermetic sysroots) but breaks any build script that needs to
                compile C/C++ code.

                Unset (`-1`, the default) defers to the
                `@rules_rust//cargo/settings:use_cc_toolchain` build setting
                which itself defaults to enabled. Set to `1` to force enable
                or `0` to force disable for a specific target.
            """),
            default = -1,
            values = [-1, 0, 1],
        ),
        "use_default_shell_env": attr.int(
            doc = dedent("""\
                Whether or not to include the default shell environment for the build
                script action. By default Bazel's `default_shell_env` is set for build
                script actions so crates like `cmake` can probe $PATH to find tools.
            """),
            default = -1,
            values = [-1, 0, 1],
        ),
        "version": attr.string(
            doc = "The semantic version (semver) of the crate",
        ),
        "_cargo_build_script_runner": attr.label(
            executable = True,
            allow_files = True,
            default = Label("//cargo/private/cargo_build_script_runner:runner"),
            cfg = "exec",
        ),
        "_cargo_manifest_dir_filename_suffixes_to_retain": attr.label(
            default = Label("//cargo/settings:cargo_manifest_dir_filename_suffixes_to_retain"),
        ),
        "_debug_std_streams_output_group": attr.label(
            default = Label("//cargo/settings:debug_std_streams_output_group"),
        ),
        "_default_use_cc_toolchain": attr.label(
            default = Label("//cargo/settings:use_cc_toolchain"),
        ),
        "_default_use_default_shell_env": attr.label(
            default = Label("//cargo/settings:use_default_shell_env"),
        ),
        "_emit_build_script_warnings": attr.label(
            default = Label("//cargo/settings:emit_build_script_warnings"),
        ),
        "_experimental_symlink_execroot": attr.label(
            default = Label("//cargo/settings:experimental_symlink_execroot"),
        ),
        "_llvm_ar": attr.label(
            allow_single_file = True,
            default = Label("@llvm//tools:llvm-ar"),
            cfg = "exec",
        ),
        "_out_dir_volatile_file_basenames": attr.label(
            default = Label("//cargo/settings:out_dir_volatile_file_basenames"),
        ),
    },
    fragments = ["cpp"],
    toolchains = [
        config_common.toolchain_type(rust_common.toolchain_type, mandatory = True),
        config_common.toolchain_type(rust_common.cargo_toolchain_type, mandatory = False),
    ] + use_cc_toolchain(mandatory = False),
)

def _merge_env_dict(prefix_dict, suffix_dict):
    """Merges suffix_dict into prefix_dict, appending rather than replacing certain env vars."""
    for key in ["CFLAGS", "CXXFLAGS", "LDFLAGS"]:
        if key in prefix_dict and key in suffix_dict and prefix_dict[key]:
            suffix = suffix_dict.pop(key)
            if type(prefix_dict[key]) == "string":
                prefix = prefix_dict[key] + " "
                prefix_dict[key] = [prefix] + suffix if type(suffix) == "list" else prefix + suffix
            else:
                prefix_dict[key] = struct(suffix = [" "] + (suffix if type(suffix) == "list" else [suffix]))
    prefix_dict.update(suffix_dict)

def _fail_on_rlocationpath_env(env):
    for key, value in env.items():
        if "$(rlocationpath" in value:
            fail(
                "cargo_build_script build_script_env does not support $(rlocationpath ...) in '{}'; use $(execpath ...) or $(location ...) for files needed while running the build script".format(key),
            )

def name_to_pkg_name(name):
    """Sanitize the name of cargo_build_script targets.

    Args:
        name (str): The name value pass to the `cargo_build_script` wrapper.

    Returns:
        str: A cleaned up name for a build script target.
    """
    if name.endswith("_bs"):
        return name[:-len("_bs")]
    return name
