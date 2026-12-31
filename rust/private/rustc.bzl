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

"""Functionality for constructing actions that invoke the Rust compiler"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//lib:structs.bzl", "structs")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "@bazel_tools//tools/build_defs/cc:action_names.bzl",
    "CPP_LINK_DYNAMIC_LIBRARY_ACTION_NAME",
    "CPP_LINK_EXECUTABLE_ACTION_NAME",
    "CPP_LINK_STATIC_LIBRARY_ACTION_NAME",
)
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_debug_helper.bzl", "create_debug_packager_actions")
load("@rules_cc//cc/common:cc_helper.bzl", "cc_helper", "linker_mode")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_cc//cc/common:debug_package_info.bzl", "DebugPackageInfo")
load("@rust_cc_compat//:fdo.bzl", "get_fdo_variables_and_inputs")
load(":cargo_roots.bzl", "bind_cargo_roots")
load(":common.bzl", "rust_common")
load(":location_expansion.bzl", "location_expansion")
load(":lto.bzl", "construct_lto_arguments")
load(
    ":pic_utils.bzl",
    "should_use_pic",
)
load(
    ":providers.bzl",
    "AllocatorLibrariesImplInfo",
    "AllocatorLibrariesInfo",
    "AlwaysEnableMetadataOutputGroupsInfo",
    "LintsInfo",
    "RustcOutputDiagnosticsInfo",
    "UnstableRustFeaturesInfo",
    _BuildInfo = "BuildInfo",
)
load(":rustc_resource_set.bzl", "get_rustc_resource_set", "is_codegen_units_enabled")
load(":stamp.bzl", "is_stamping_enabled")
load(
    ":utils.bzl",
    "expand_dict_value_locations",
    "expand_list_element_locations",
    "find_cc_toolchain",
    "get_lib_name_default",
    "get_lib_name_for_windows",
    "get_preferred_artifact",
    "is_exec_configuration",
    "make_static_lib_symlink",
    "matches_prefix_filter",
    "parse_env_strings",
    "relativize",
)

# This feature is disabled unless one of the dependencies is a cc_library.
# Authors of C++ toolchains can place linker flags that should only be applied
# when linking with C objects in a feature with this name, or require this
# feature from other features which needs to be disabled together.
RUST_LINK_CC_FEATURE = "rules_rust_link_cc"

BuildInfo = _BuildInfo
has_location_expansion = location_expansion.has_location_expansion

AliasableDepInfo = provider(
    doc = "A provider mapping an alias name to a Crate's information.",
    fields = {
        "dep": "CrateInfo",
        "name": "str",
    },
)

_error_format_values = ["human", "json", "short"]

ErrorFormatInfo = provider(
    doc = "Set the --error-format flag for all rustc invocations",
    fields = {"error_format": "(string) [" + ", ".join(_error_format_values) + "]"},
)

ExtraRustcEnvInfo = provider(
    doc = "Pass each value as an environment variable to non-exec rustc invocations",
    fields = {"extra_rustc_env": "List[string] Extra env to pass to rustc in non-exec configuration"},
)

ExtraExecRustcEnvInfo = provider(
    doc = "Pass each value as an environment variable to exec rustc invocations",
    fields = {"extra_exec_rustc_env": "List[string] Extra env to pass to rustc in exec configuration"},
)

ExtraRustcFlagsInfo = provider(
    doc = "Pass each value as an additional flag to non-exec rustc invocations",
    fields = {"extra_rustc_flags": "List[string] Extra flags to pass to rustc in non-exec configuration"},
)

ExtraExecRustcFlagsInfo = provider(
    doc = "Pass each value as an additional flag to exec rustc invocations",
    fields = {"extra_exec_rustc_flags": "List[string] Extra flags to pass to rustc in exec configuration"},
)

PerCrateRustcFlagsInfo = provider(
    doc = "Pass each value as an additional flag to non-exec rustc invocations for crates matching the provided filter",
    fields = {"per_crate_rustc_flags": "List[string] Extra flags to pass to rustc in non-exec configuration"},
)

UnstableSelfProfileInfo = provider(
    doc = "Passes -Zself-profile and -Zself-profile-events flags to matching rust crates.",
    fields = {
        "events": (
            "List[tuple[str, str]]: A list of `(pattern, event_types)` pairs. The `pattern` " +
            "matches against a target's label (with leading `@//` stripped) or " +
            "its execution path (an empty `pattern` matches all targets). The `event_types` " +
            "specifies comma-separated categories of self-profile events to pass to " +
            "`-Zself-profile-events` (e.g., `all`)."
        ),
    },
)

def _get_rustc_env(attr, toolchain, crate_name):
    """Gathers rustc environment variables

    Args:
        attr (struct): The current target's attributes
        toolchain (rust_toolchain): The current target's rust toolchain context
        crate_name (str): The name of the crate to be compiled

    Returns:
        dict: Rustc environment variables
    """
    version = attr.version if hasattr(attr, "version") else "0.0.0"
    major, minor, patch = version.split(".", 2)
    if "-" in patch:
        patch, pre = patch.split("-", 1)
    else:
        pre = ""

    result = {
        "CARGO_CFG_TARGET_ARCH": "" if toolchain.target_arch == None else toolchain.target_arch,
        "CARGO_CFG_TARGET_OS": "" if toolchain.target_os == None else toolchain.target_os,
        "CARGO_CRATE_NAME": crate_name,
        "CARGO_PKG_AUTHORS": "",
        "CARGO_PKG_DESCRIPTION": "",
        "CARGO_PKG_HOMEPAGE": "",
        "CARGO_PKG_NAME": attr.name,
        "CARGO_PKG_VERSION": version,
        "CARGO_PKG_VERSION_MAJOR": major,
        "CARGO_PKG_VERSION_MINOR": minor,
        "CARGO_PKG_VERSION_PATCH": patch,
        "CARGO_PKG_VERSION_PRE": pre,
    }
    return result

def get_compilation_mode_opts(ctx, toolchain):
    """Gathers rustc flags for the current compilation mode (opt/debug)

    Args:
        ctx (ctx): The current rule's context object
        toolchain (rust_toolchain): The current rule's `rust_toolchain`

    Returns:
        struct: See `_rust_toolchain_impl` for more details
    """
    comp_mode = ctx.var["COMPILATION_MODE"]
    if not comp_mode in toolchain.compilation_mode_opts:
        fail("Unrecognized compilation mode {} for toolchain.".format(comp_mode))

    return toolchain.compilation_mode_opts[comp_mode]

def _are_linkstamps_supported(feature_configuration):
    return hasattr(cc_common, "register_linkstamp_compile_action") and cc_common.action_is_enabled(
        feature_configuration = feature_configuration,
        action_name = ACTION_NAMES.linkstamp_compile,
    )

def _is_proc_macro(crate_info):
    return "proc-macro" in (crate_info.type, crate_info.wrapped_crate_type)

def collect_deps(
        deps,
        proc_macro_deps,
        aliases,
        extra_named_deps = None,
        collect_linkstamps = True,
        requires_configured_runtime = False):
    """Walks through dependencies and collects the transitive dependencies.

    Args:
        deps (list): The deps from ctx.attr.deps.
        proc_macro_deps (list): The proc_macro deps from `filter_deps(ctx)`.
        aliases (dict): A dict mapping aliased targets to their actual Crate information.
        extra_named_deps (depset[AliasableDepInfo], optional): Extra named dependencies.
        collect_linkstamps (bool, optional): Whether to inspect C++ deps for linkstamps.
        requires_configured_runtime (bool): This crate embeds a path it will open when loaded by rustc.

    Returns:
        tuple: Returns a tuple of:
            DepInfo,
            BuildInfo,
            linkstamps (depset[CcLinkstamp]): A depset of CcLinkstamps that need to be compiled and linked into all linked binaries when applicable.

    """
    direct_deps = []

    direct_crates = []
    transitive_crates = []

    transitive_data = []
    transitive_proc_macro_data = []
    proc_macros_require_configured_paths = False
    transitive_noncrates = []

    direct_build_infos = []
    transitive_build_infos = []

    direct_link_search_paths = []
    transitive_link_search_paths = []

    build_info = None
    linkstamps = []

    direct_crate_outputs = []
    transitive_crate_outputs = []

    direct_metadata_outputs = []
    transitive_metadata_outputs = []

    crate_deps = []
    for dep in deps + proc_macro_deps:
        crate_group = getattr(dep, "crate_group_info", None)
        if crate_group:
            crate_deps.extend(crate_group.dep_variant_infos.to_list())
        else:
            crate_deps.append(dep)

    aliases = {
        (k[rust_common.crate_info].owner if rust_common.crate_info in k else k.label): v
        for k, v in aliases.items()
    }
    for dep in crate_deps:
        crate_info = dep.crate_info
        dep_info = dep.dep_info
        cc_info = dep.cc_info
        dep_build_info = dep.build_info

        if collect_linkstamps and cc_info:
            for li in cc_info.linking_context.linker_inputs.to_list():
                linkstamps.extend(li.linkstamps)

        if crate_info:
            # This dependency is a rust_library
            direct_deps.append(AliasableDepInfo(
                name = aliases.get(crate_info.owner, crate_info.name),
                dep = crate_info,
            ))

            is_proc_macro = _is_proc_macro(crate_info)

            direct_crates.append(crate_info)
            if not is_proc_macro:
                transitive_crates.append(dep_info.transitive_crates)

            # Follow the same edges as the data files that the macro opens.
            dep_requires_configured_runtime = getattr(dep_info, "requires_configured_runtime", False)
            if is_proc_macro:
                # This macro runs here. Macros used to build it ran earlier.
                if dep_requires_configured_runtime:
                    proc_macros_require_configured_paths = True

                # This crate's data and its non-macro dependencies' data are proc macro data.
                transitive_proc_macro_data.append(crate_info.data)
                transitive_proc_macro_data.append(dep_info.transitive_data)
            else:
                # A library can be linked into a macro or re-export a macro.
                # We cannot tell private uses from re-exports, so downstream
                # compilations may lose mapping even without expanding it.
                if dep_requires_configured_runtime:
                    requires_configured_runtime = True
                if getattr(dep_info, "proc_macros_require_configured_paths", False):
                    proc_macros_require_configured_paths = True

                # This crate's proc macro dependencies' data are proc macro data.
                transitive_proc_macro_data.append(dep_info.transitive_proc_macro_data)

                # Track transitive non-macro data in case a proc macro depends on this crate.
                transitive_data.append(crate_info.data)
                transitive_data.append(dep_info.transitive_data)

            # If this dependency produces metadata, add it to the metadata outputs.
            # If it doesn't (for example a custom library that exports crate_info),
            # we depend on crate_info.output.
            depend_on = crate_info.metadata
            if not crate_info.metadata or not crate_info.metadata_supports_pipelining:
                depend_on = crate_info.output

            # If this dependency is a proc_macro, it still can be used for lib crates
            # that produce metadata.
            # In that case, we don't depend on its metadata dependencies.
            direct_metadata_outputs.append(depend_on)
            if not is_proc_macro:
                transitive_metadata_outputs.append(dep_info.transitive_metadata_outputs)

            direct_crate_outputs.append(crate_info.output)
            if not is_proc_macro:
                transitive_crate_outputs.append(dep_info.transitive_crate_outputs)

            if not is_proc_macro:
                transitive_noncrates.append(dep_info.transitive_noncrates)
                transitive_link_search_paths.append(dep_info.link_search_path_files)

            transitive_build_infos.append(dep_info.transitive_build_infos)

            # If the dep is a dylib, include its own CcInfo in transitive_noncrates
            # so downstream binaries get the RPATH and runfiles for the .so
            if crate_info.type == "dylib" and cc_info:
                transitive_noncrates.append(cc_info.linking_context.linker_inputs)
        elif cc_info or dep_build_info:
            if cc_info:
                transitive_noncrates.append(cc_info.linking_context.linker_inputs)

                # Rust code linked by native symbol can run inside a proc macro.
                if getattr(dep_info, "requires_configured_runtime", False):
                    requires_configured_runtime = True

            if dep_build_info:
                if build_info:
                    fail("Several deps are providing build information, " +
                         "only one is allowed in the dependencies")
                build_info = dep_build_info
                direct_build_infos.append(build_info)
                if build_info.link_search_paths:
                    direct_link_search_paths.append(build_info.link_search_paths)
                transitive_data.append(build_info.compile_data)
        else:
            fail("rust targets can only depend on rust_library, rust_*_library or cc_library " +
                 "targets.")

    return (
        rust_common.dep_info(
            requires_configured_runtime = requires_configured_runtime,
            proc_macros_require_configured_paths = proc_macros_require_configured_paths,
            direct_crates = depset(
                direct_deps,
                transitive = [extra_named_deps] if extra_named_deps else [],
            ),
            transitive_crates = depset(
                direct_crates,
                transitive = transitive_crates,
            ),
            transitive_data = depset(
                transitive = transitive_data,
            ),
            transitive_proc_macro_data = depset(
                transitive = transitive_proc_macro_data,
            ),
            transitive_noncrates = depset(
                transitive = transitive_noncrates,
                order = "topological",  # dylib link flag ordering matters.
            ),
            transitive_crate_outputs = depset(
                direct_crate_outputs,
                transitive = transitive_crate_outputs,
            ),
            transitive_metadata_outputs = depset(
                direct_metadata_outputs,
                transitive = transitive_metadata_outputs,
            ),
            transitive_build_infos = depset(
                direct_build_infos,
                transitive = transitive_build_infos,
            ),
            link_search_path_files = depset(
                direct_link_search_paths,
                transitive = transitive_link_search_paths,
            ),
            dep_env = build_info.dep_env if build_info else None,
        ),
        build_info,
        depset(linkstamps),
    )

def _collect_libs_from_linker_inputs(linker_inputs, use_pic):
    # TODO: We could let the user choose how to link, instead of always preferring to link static libraries.
    return [
        get_preferred_artifact(lib, use_pic)
        for li in linker_inputs
        for lib in li.libraries
    ]

def get_cc_user_link_flags(ctx):
    """Get the current target's linkopt flags

    Args:
        ctx (ctx): The current rule's context object

    Returns:
        depset: The flags passed to Bazel by --linkopt option.
    """
    return ctx.fragments.cpp.linkopts

def _msvc_libpath(arg):
    """Returns the `-LIBPATH:<dir>` spelling of an MSVC library search path argument, or None."""
    if arg.startswith("/clang:"):
        arg = arg[len("/clang:"):]
    if arg[:9].lower() in ("/libpath:", "-libpath:"):
        return "-LIBPATH:" + arg[9:]
    return None

def get_linker_and_args(ctx, crate_type, toolchain, cc_toolchain, feature_configuration, rpaths, add_flags_for_binary = False):
    """Gathers cc_common linker information

    Args:
        ctx (ctx): The current target's context object
        crate_type (str): The target crate's type (i.e. "bin", "proc-macro", etc.).
        toolchain (rust_toolchain): The current Rust toolchain.
        cc_toolchain (CcToolchain): cc_toolchain for which we are creating build variables.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        rpaths (depset): Depset of directories where loader will look for libraries at runtime.
        add_flags_for_binary (bool, optional): Whether to add "bin" link flags to the command regardless of `crate_type`.


    Returns:
        tuple: A tuple of the following items:
            - (str): The tool path for given action.
            - (bool): Whether or not the linker is a direct driver (e.g. `ld`) vs a wrapper (e.g. `gcc`).
            - (sequence): A flattened command line flags for given action.
            - (dict): Environment variables to be set for given action.
    """
    linker_config = _get_linker_config(ctx, crate_type, toolchain, cc_toolchain, feature_configuration, rpaths, add_flags_for_binary)
    return (
        _get_linker_path(linker_config),
        linker_config.is_direct_driver,
        _get_linker_args(linker_config),
        _get_cc_env(linker_config),
    )

_LinkerConfigInfo = provider(fields = [
    "action_name",
    "feature_configuration",
    "is_direct_driver",
    "rpaths",
    "rust_linker",
    "target_abi",
    "target_arch",
    "target_os",
    "variables",
])

def _get_linker_config(ctx, crate_type, toolchain, cc_toolchain, feature_configuration, rpaths, add_flags_for_binary):
    user_link_flags = get_cc_user_link_flags(ctx)

    cc_linker = None
    action_name = None
    link_variables = None

    if cc_toolchain:
        if crate_type in ("bin") or add_flags_for_binary:
            is_linking_dynamic_library = False
            action_name = CPP_LINK_EXECUTABLE_ACTION_NAME
        elif crate_type in ("dylib"):
            is_linking_dynamic_library = True
            action_name = CPP_LINK_DYNAMIC_LIBRARY_ACTION_NAME
        elif crate_type in ("staticlib"):
            is_linking_dynamic_library = False
            action_name = CPP_LINK_STATIC_LIBRARY_ACTION_NAME
        elif crate_type in ("cdylib", "proc-macro"):
            # Proc macros get compiled as shared libraries to be loaded by the compiler.
            is_linking_dynamic_library = True
            action_name = CPP_LINK_DYNAMIC_LIBRARY_ACTION_NAME
        elif crate_type in ("lib", "rlib"):
            fail("Invalid `crate_type` for linking action: {}".format(crate_type))
        else:
            fail("Unknown `crate_type`: {}".format(crate_type))

        link_variables = cc_common.create_link_variables(
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            is_linking_dynamic_library = is_linking_dynamic_library,
            runtime_library_search_directories = rpaths,
            user_link_flags = user_link_flags,
        )
        cc_linker = cc_common.get_tool_for_action(
            feature_configuration = feature_configuration,
            action_name = action_name,
        )

    use_bpf_linker = toolchain.target_arch in ("bpfeb", "bpfel") and toolchain.linker
    use_rust_linker = not cc_linker or toolchain.linker_preference == "rust" or use_bpf_linker
    if use_rust_linker and not toolchain.linker:
        fail("No linker available for rustc. Either `rust_toolchain.linker` must be set or a `cc_toolchain` configured for the current configuration.")

    # Keep CcToolchainVariables and the Rust linker File until map_each runs so
    # cc_common and File.path use the Rustc action's path mapper.
    return _LinkerConfigInfo(
        feature_configuration = feature_configuration,
        action_name = action_name,
        variables = link_variables,
        rust_linker = toolchain.linker if use_rust_linker else None,
        is_direct_driver = use_rust_linker and toolchain.linker_type == "direct",
        target_abi = toolchain.target_abi,
        target_arch = toolchain.target_arch,
        target_os = toolchain.target_os,
        rpaths = rpaths,
    )

def _get_linker_path(linker_config):
    if linker_config.rust_linker:
        return linker_config.rust_linker.path
    return cc_common.get_tool_for_action(
        feature_configuration = linker_config.feature_configuration,
        action_name = linker_config.action_name,
    )

def _get_cc_env(config):
    if config.variables == None:
        return {}
    return cc_common.get_environment_variables(
        feature_configuration = config.feature_configuration,
        action_name = config.action_name,
        variables = config.variables,
    )

def _link_env_assignments(sources):
    # Expand once per C++ action, with the compiler action's path mapper.
    by_action = {}
    assignments = []
    for key, source in sources:
        if type(source) == "File":
            assignments.append(key + "=${pwd}/" + source.path)
        else:
            if source.action_name not in by_action:
                by_action[source.action_name] = _get_cc_env(source)
            assignments.append(key + "=" + by_action[source.action_name][key])
    return assignments

def _msvc_linker_args_from_cc(link_args):
    """Accommodate clang-cl forwarding when Rust selects a direct MSVC linker.

    This only decodes -Xlinker/-Wl, (including /clang:) and preserves native
    LIBPATH flags. It does not reproduce compiler-driver runtime selection or expand
    -resource-dir: https://github.com/hermeticbuild/hermetic-llvm/issues/910.
    """
    driver_args = []
    clang_args = []
    linker_operand = False
    for arg in link_args:
        if not linker_operand and arg.startswith("/clang:"):
            clang_args.append(arg.removeprefix("/clang:"))
        else:
            driver_args.append(arg)
            linker_operand = not linker_operand and arg == "-Xlinker"

    # Clang parses /clang: arguments separately and appends them after the
    # original arguments. Do not pair an -Xlinker across these two streams.
    result = []
    for stream in [driver_args, clang_args]:
        skip_next = False
        for i, arg in enumerate(stream):
            if skip_next:
                skip_next = False
            elif arg == "-Xlinker" and i + 1 < len(stream):
                result.append(stream[i + 1])
                skip_next = True
            elif arg.startswith("-Wl,"):
                result.extend(arg[4:].split(","))
            else:
                libpath = _msvc_libpath(arg)
                if libpath:
                    result.append(libpath)
    return result

def _get_linker_args(linker_config):
    link_args = []
    if linker_config.variables != None:
        link_args.extend(cc_common.get_memory_inefficient_command_line(
            feature_configuration = linker_config.feature_configuration,
            action_name = linker_config.action_name,
            variables = linker_config.variables,
        ))

    if linker_config.rust_linker:
        # Make sure we include RPATHs for Rust ABI dylibs even when no cc_toolchain.
        if linker_config.variables == None and linker_config.rpaths:
            for rpath in linker_config.rpaths.to_list():
                link_args.append("-Wl,-rpath,$ORIGIN/" + rpath)

        # When using rust-lld directly, we still need library search paths from cc_toolchain
        # to find system libraries that rustc's stdlib depends on (like -lgcc_s, -lutil, etc.)
        # Filter link_args to only include flags that help locate libraries.
        if linker_config.target_arch in ("bpfeb", "bpfel"):
            # BPF linkers consume Rust bitcode and do not accept C toolchain arguments.
            link_args = []
        elif linker_config.is_direct_driver and linker_config.target_os == "windows" and linker_config.target_abi == "msvc":
            link_args = _msvc_linker_args_from_cc(link_args)
        elif linker_config.variables != None and link_args:
            filtered_args = []
            skip_next = False
            for i, arg in enumerate(link_args):
                if skip_next:
                    skip_next = False
                    continue

                # Strip -Wl, prefix if using direct driver (it's only for compiler drivers)
                processed_arg = arg
                if linker_config.is_direct_driver and arg.startswith("-Wl,"):
                    # Remove -Wl, prefix and split on commas (e.g., "-Wl,-rpath,/path" -> ["-rpath", "/path"])
                    # For now, we'll handle common cases; complex -Wl, args might need more sophisticated handling
                    processed_arg = arg[4:]  # Strip "-Wl,"

                # Handle macOS version flag: convert -mmacos-version-min=X.Y to -macos_version_min X.Y
                if processed_arg.startswith("-mmacos-version-min="):
                    version = processed_arg.split("=", 1)[1]
                    filtered_args.append("-macos_version_min")
                    filtered_args.append(version)
                    # Keep library search path flags

                elif processed_arg.startswith("-L"):
                    filtered_args.append(processed_arg)

                    # Keep MSVC library search paths (clang-cl spells them `/clang:/LIBPATH:`)
                elif _msvc_libpath(processed_arg):
                    filtered_args.append(_msvc_libpath(processed_arg))

                    # Keep sysroot flags (as single or two-part arguments)

                elif processed_arg == "--sysroot" or processed_arg.startswith("--sysroot="):
                    filtered_args.append(processed_arg)
                    if processed_arg == "--sysroot" and i + 1 < len(link_args):
                        # Two-part argument, keep the next arg too
                        filtered_args.append(link_args[i + 1])
                        skip_next = True

                    # Keep dynamic linker flags
                elif processed_arg.startswith("--dynamic-linker") or processed_arg == "--dynamic-linker":
                    filtered_args.append(processed_arg)
                    if processed_arg == "--dynamic-linker" and i + 1 < len(link_args):
                        filtered_args.append(link_args[i + 1])
                        skip_next = True

                    # Keep rpath-related flags
                elif processed_arg.startswith("-rpath") or processed_arg.startswith("--rpath"):
                    filtered_args.append(processed_arg)
            link_args = filtered_args

    link_env = _get_cc_env(linker_config)
    if "LIB" in link_env:
        # Needed to ensure that link.exe will use msvcrt.lib from the cc_toolchain,
        # and not a non-hermetic system version.
        # https://github.com/bazelbuild/rules_rust/issues/3256
        # I don't see a good way to stop rustc from adding the non-hermetic library search path,
        # so put our cc_toolchain library search path on the command line where it has
        # precedence over the non-hermetic path injected by rustc.
        link_args.extend([
            "-LIBPATH:" + element
            for element in link_env["LIB"].split(";")
        ])

    return link_args

# Cargo and bindgen need rustc's linker configuration with their own path mapper.
linker = struct(
    configure = _get_linker_config,
    args = _get_linker_args,
    env = _get_cc_env,
)

_EMPTY_MACOS_SDKROOT = Label("//rust/private:empty_macos_sdkroot")

def _apple_sdkroot(attr):
    macos_sdkroot = getattr(attr, "macos_sdkroot", None)
    if macos_sdkroot == None or macos_sdkroot.label == _EMPTY_MACOS_SDKROOT:
        return None

    files = macos_sdkroot[DefaultInfo].files.to_list()
    if len(files) != 1:
        fail("macos_sdkroot must provide exactly one file")

    return files[0]

# The environment variables rustc reads the Apple deployment target from,
# keyed by the OS names clang accepts in a `-target` triple and in
# `-m<os>-version-min=`.
_APPLE_DEPLOYMENT_TARGET_ENV = {
    "ios": "IPHONEOS_DEPLOYMENT_TARGET",
    "iphoneos": "IPHONEOS_DEPLOYMENT_TARGET",
    "macos": "MACOSX_DEPLOYMENT_TARGET",
    "macosx": "MACOSX_DEPLOYMENT_TARGET",
    "tvos": "TVOS_DEPLOYMENT_TARGET",
    "visionos": "XROS_DEPLOYMENT_TARGET",
    "watchos": "WATCHOS_DEPLOYMENT_TARGET",
    "xros": "XROS_DEPLOYMENT_TARGET",
}

def _split_os_version(os_version):
    """Splits `macosx26.0` into `("macosx", "26.0")`. The version may be empty."""
    for i in range(len(os_version)):
        if os_version[i].isdigit():
            return os_version[:i], os_version[i:]
    return os_version, ""

def apple_deployment_target_env(link_args):
    """Derives the Apple deployment target variable rustc expects from linker arguments.

    An Apple cc_toolchain tells clang its deployment target through the
    `-target` triple (e.g. `arm64-apple-macosx26.0`) or `-m<os>-version-min=`.
    rustc does not read the link args it forwards: it takes the deployment
    target from `MACOSX_DEPLOYMENT_TARGET` and its per-OS siblings and, when
    those are unset, from its own default, which it passes to the linker as
    `-m<os>-version-min=`. clang then warns about the conflicting options on
    every link (bazelbuild/rules_rust#4149).

    As in clang, a version carried by the last `-target` triple wins over
    `-m<os>-version-min=`.

    Args:
        link_args (list): The linker arguments forwarded to rustc.

    Returns:
        dict: The deployment target variable to set for rustc, if any.
    """
    triple = None
    version_min = None
    for i, arg in enumerate(link_args):
        if arg == "-target" and i + 1 < len(link_args):
            triple = link_args[i + 1]
        elif arg.startswith("--target="):
            triple = arg[len("--target="):]
        elif arg.startswith("-m") and "-version-min=" in arg:
            version_min = arg[len("-m"):].split("-version-min=", 1)

    os, version = None, None
    if triple:
        parts = triple.split("-")
        if len(parts) >= 3 and parts[1] == "apple":
            os, version = _split_os_version(parts[2])
    if not version and version_min:
        # `-mios-simulator-version-min=` names the OS before the environment.
        os, version = version_min[0].split("-")[0], version_min[1]

    var = _APPLE_DEPLOYMENT_TARGET_ENV.get(os)
    if not var or not version:
        return {}
    return {var: version}

def symlink_for_ambiguous_lib(ctx, toolchain, lib, reserved_names, index):
    """Constructs a disambiguating symlink for a library dependency.

    Args:
      ctx (ctx): The rule context.
      toolchain: The Rust toolchain object.
      lib (File): The library to symlink to.
      reserved_names (dict): Real library names in this link.
      index (int): First alias suffix to try.

    Returns:
      (File, int): The symlink and the next suffix to try.
    """
    # FIXME: Once the relative order part of the native-link-modifiers rustc
    # feature is stable, we should be able to eliminate the need to construct
    # symlinks by passing the full paths to the libraries.
    # https://github.com/rust-lang/rust/issues/81490.

    lib_name = get_lib_name_for_windows(lib) if toolchain.target_abi == "msvc" else get_lib_name_default(lib)

    if toolchain.target_abi == "msvc":
        prefix = ""
        extension = ".lib"
    elif lib_name.endswith(".pic"):
        # Strip the .pic suffix
        lib_name = lib_name[:-4]
        prefix = "lib"
        extension = ".pic.a"
    else:
        prefix = "lib"
        extension = ".a"

    # A hash of lib.path would bake the configuration into rustc's -l flags.
    # Keep ordinary numbered archives like Cargo's libfoo-0.a out of the
    # alias namespace. Build script outputs are absent from linker_inputs.
    lib_name += "-rules_rust"

    # Skip real names even when they occur later in the link. At most
    # len(reserved_names) candidates can be taken.
    for _ in range(len(reserved_names) + 1):
        lookup_name = "{}-{}{}".format(lib_name, index, ".pic" if extension == ".pic.a" else "")
        if lookup_name.lower() not in reserved_names:
            break
        index += 1
    symlink_name = "{}{}-{}{}".format(prefix, lib_name, index, extension)

    # Keep nested target names distinct (a/tool and b/tool). The crate output
    # can belong to another package when linking a rust_doc_test.
    symlink = ctx.actions.declare_file("_ambiguous_libs/" + ctx.label.name + "/" + symlink_name)
    ctx.actions.symlink(
        output = symlink,
        target_file = lib,
        progress_message = "Creating symlink to ambiguous lib: {}".format(lib.path),
    )
    return symlink, index + 1

def _disambiguate_libs(ctx, toolchain, linker_inputs, use_pic):
    """Constructs disambiguating symlinks for ambiguous library dependencies.

    Args:
      ctx (ctx): The rule context.
      toolchain: The Rust toolchain object.
      linker_inputs (list[LinkerInput]): The target crate's native linker inputs.
      use_pic: (boolean): Whether the build should use PIC.

    Returns:
      dict[File, File]: A mapping from ambiguous library artifacts to their
        disambiguating symlink.
    """
    # FIXME: Once the relative order part of the native-link-modifiers rustc
    # feature is stable, we should be able to eliminate the need to construct
    # symlinks by passing the full paths to the libraries.
    # https://github.com/rust-lang/rust/issues/81490.

    # Collect distinct Files requiring aliases. Defer naming until all real
    # lookup names are known, including those later in the link.
    ambiguous_libs = {}
    visited_libs = {}
    get_lib_name = get_lib_name_for_windows if toolchain.target_abi == "msvc" else get_lib_name_default
    for link_input in linker_inputs:
        for lib in link_input.libraries:
            artifact = get_preferred_artifact(lib, use_pic)
            name = get_lib_name(artifact)

            # Dynamic libraries also occupy lookup names but never need archive aliases.
            if _is_dylib(lib):
                visited_libs.setdefault(name, None)
                continue

            # On Linux-like platforms, normally library base names start with
            # `lib`, following the pattern `lib[name].(a|lo)` and we pass
            # -lstatic=name.
            # On Windows, the base name looks like `name.lib` and we pass
            # -lstatic=name.
            # FIXME: Under the native-link-modifiers unstable rustc feature,
            # we could use -lstatic:+verbatim instead.
            needs_symlink_to_standardize_name = (
                toolchain.target_os.startswith(("linux", "mac", "darwin")) and
                artifact.basename.endswith(".a") and not artifact.basename.startswith("lib")
            ) or (
                toolchain.target_os.startswith("windows") and not artifact.basename.endswith(".lib")
            )

            previous = visited_libs.get(name)
            if previous and previous != artifact:
                ambiguous_libs[previous] = None
                ambiguous_libs[artifact] = None
            elif needs_symlink_to_standardize_name:
                ambiguous_libs[artifact] = None
            visited_libs[name] = artifact

    if not ambiguous_libs:
        return {}

    # A generated alias must not shadow a real library on case-insensitive
    # filesystems. Leave the original linker names and their order intact.
    reserved_names = {name.lower(): True for name in visited_libs}
    symlinks = {}
    index = 0
    for lib in ambiguous_libs:
        symlinks[lib], index = symlink_for_ambiguous_lib(ctx, toolchain, lib, reserved_names, index)
    return symlinks

def _depend_on_metadata(crate_info, depend_on_metadata = None):
    """Determines if we can depend on metadata for this crate.

    By default (when pipelining is disabled or when the crate type needs to link against
    objects) we depend on the set of object files (.rlib).
    When pipelining is enabled and the crate type supports depending on metadata,
    we depend on hollow .rlib files.
    Callers can override this: rustdoc tests always depend on objects, and actions that
    only emit metadata (clippy) always depend on metadata.

    Args:
        crate_info (CrateInfo): The Crate to determine this for.
        depend_on_metadata (bool, optional): `True` to always depend on metadata, `False` to always
            depend on objects, `None` to infer it from the crate type.

    Returns:
        Whether we can depend on metadata for this crate.
    """
    if depend_on_metadata != None:
        return depend_on_metadata

    return crate_info.type in ("rlib", "lib")

def resolve_cc_runtime_linkage(ctx):
    """Resolve the effective C++ runtime linkage for a target.

    Driven by the per-target `cc_runtime_linkage` attribute, which only exists on
    shared-library rules; other rules default to "dynamic" via the getattr default.
    """
    return getattr(ctx.attr, "cc_runtime_linkage", "dynamic")

def get_cc_toolchain_runtime_libs(cc_toolchain, feature_configuration, crate_type, linkage = "dynamic"):
    if not cc_toolchain:
        return depset()

    if crate_type in ["dylib", "cdylib"] and linkage != "static":
        # For shared libraries we want to link C++ runtime library dynamically
        # (for example libstdc++.so or libc++.so).
        return cc_toolchain.dynamic_runtime_lib(feature_configuration = feature_configuration)

    # For all other crate types -- and for shared libraries when static linkage
    # is requested -- we link the C++ runtime library statically (for example
    # libstdc++.a or libc++.a) so the output carries no external C++ runtime dep.
    return cc_toolchain.static_runtime_lib(feature_configuration = feature_configuration)

def collect_inputs(
        ctx,
        file,
        files,
        linkstamps,
        toolchain,
        cc_toolchain,
        feature_configuration,
        crate_info,
        dep_info,
        build_info,
        lint_files,
        depend_on_metadata = None,
        sysroot_files = None,
        experimental_use_cc_common_link = False,
        include_link_flags = True,
        force_link_inputs = False,
        runtime_libs = None,
        linker_inputs = None):
    """Gather's the inputs and required input information for a rustc action

    Args:
        ctx (ctx): The rule's context object.
        file (struct): A struct containing files defined in label type attributes marked as `allow_single_file`.
        files (struct): A struct of all inputs (`ctx.files`). When aspects are involved, the rule context
            may not correspond to a rust target, so check that files attributes are present before accessing them.
        linkstamps (depset): A depset of CcLinkstamps that need to be compiled and linked into all linked binaries.
        toolchain (rust_toolchain): The current `rust_toolchain`.
        cc_toolchain (CcToolchainInfo): The current `cc_toolchain`.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        crate_info (CrateInfo): The Crate information of the crate to process build scripts for.
        dep_info (DepInfo): The target Crate's dependency information.
        build_info (BuildInfo): The target Crate's build settings.
        lint_files (list): List of files with rustc args for the Crate's lint settings.
        depend_on_metadata (bool, optional): Whether to use metadata or objects for crate dependencies.
            Defaults to using metadata for library dependencies of rlib and lib targets.
        sysroot_files (depset, optional): Sysroot files for this action, combined with toolchain.support_files.
        experimental_use_cc_common_link (bool, optional): Whether rules_rust uses cc_common.link to link
            rust binaries.
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        force_link_inputs (bool, optional): Whether to collect linker inputs even when the crate type would
            normally be handled as a non-linking compile action.
        runtime_libs (depset[File], optional): Runtime libraries from the C++ toolchain
            selected for `crate_info.type`.
        linker_inputs (list, optional): Native inputs already flattened for link feature selection.

    Returns:
        tuple: A tuple: A tuple of the following items:
            - (list): A list of all build info `OUT_DIR` File objects
            - (File|None): The `File` of the current build info's `OUT_DIR`,
              or `None` when no build script supplies one.
            - (File): An optional path to a generated environment file from a `cargo_build_script` target
            - (depset[File]): All direct and transitive build flag files from the current build info
            - (list[File]): Linkstamp outputs
            - (dict[File, File]): Ambiguous libs, see `_disambiguate_libs`.
    """
    linker_script = getattr(file, "linker_script", None)

    # TODO: As of writing this comment Bazel used Java CcToolchainInfo.
    # However there is ongoing work to rewrite provider in Starlark.
    # rules_rust is not coupled with Bazel release. Remove conditional and change to
    # _linker_files once Starlark CcToolchainInfo is visible to Bazel.
    # https://github.com/bazelbuild/rules_rust/issues/2425
    if not cc_toolchain:
        linker_depset = depset()
    elif hasattr(cc_toolchain, "_linker_files"):
        linker_depset = cc_toolchain._linker_files
    else:
        linker_depset = cc_toolchain.linker_files()
    compilation_mode = ctx.var["COMPILATION_MODE"]

    use_pic = should_use_pic(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_type = crate_info.type,
        compilation_mode = compilation_mode,
        toolchain = toolchain,
    )

    # Pass linker inputs only for linking-like actions, not for example where
    # the output is rlib. This avoids quadratic behavior where transitive noncrates are
    # flattened on each transitive rust_library dependency.
    is_linking_action = crate_info.type not in ("lib", "rlib") or force_link_inputs

    libs_from_linker_inputs = []
    ambiguous_libs = {}
    if is_linking_action:
        if linker_inputs == None:
            linker_inputs = dep_info.transitive_noncrates.to_list()
        ambiguous_libs = _disambiguate_libs(ctx, toolchain, linker_inputs, use_pic)
        libs_from_linker_inputs = _collect_libs_from_linker_inputs(linker_inputs, use_pic) + [
            additional_input
            for linker_input in linker_inputs
            for additional_input in linker_input.additional_inputs
        ] + ambiguous_libs.values()

    # Compute linkstamps. Use the inputs of the binary as inputs to the
    # linkstamp action to ensure linkstamps are rebuilt whenever binary inputs
    # change.
    linkstamp_outs = []

    transitive_crate_outputs = dep_info.transitive_crate_outputs
    if _depend_on_metadata(crate_info, depend_on_metadata):
        transitive_crate_outputs = dep_info.transitive_metadata_outputs

    nolinkstamp_compile_direct_inputs = []
    if build_info:
        if build_info.rustc_env:
            nolinkstamp_compile_direct_inputs.append(build_info.rustc_env)
        if build_info.flags:
            nolinkstamp_compile_direct_inputs.append(build_info.flags)

    # The old default behavior was to include data files at compile time.
    # This flag controls whether to include data files in compile_data.
    if not toolchain._incompatible_do_not_include_data_in_compile_data and hasattr(files, "data"):
        nolinkstamp_compile_direct_inputs += files.data

    if toolchain.target_json:
        nolinkstamp_compile_direct_inputs.append(toolchain.target_json)

    if linker_script:
        nolinkstamp_compile_direct_inputs.append(linker_script)

    if hasattr(files, "macos_sdkroot"):
        nolinkstamp_compile_direct_inputs += files.macos_sdkroot

    if runtime_libs == None:
        runtime_libs = get_cc_toolchain_runtime_libs(cc_toolchain, feature_configuration, crate_info.type, resolve_cc_runtime_linkage(ctx))

    if sysroot_files == None:
        toolchain_files = [toolchain.compile_files]
    else:
        toolchain_files = [sysroot_files, toolchain.support_files]

    # Relative includes use staged files. $(execpath) names the originals,
    # including those inherited by a wrapped test. Custom rules that supply
    # bare Labels already provide their files through compile_data.
    declared_compile_data = [
        target.files
        for target in crate_info.compile_data_targets.to_list()
        if type(target) == "Target"
    ]
    nolinkstamp_compile_inputs = depset(
        nolinkstamp_compile_direct_inputs +
        ([] if experimental_use_cc_common_link else libs_from_linker_inputs),
        transitive = declared_compile_data + [
            crate_info.srcs,
            transitive_crate_outputs,
            crate_info.compile_data,
            dep_info.transitive_proc_macro_data,
        ] + toolchain_files + ([] if experimental_use_cc_common_link or not is_linking_action else [
            runtime_libs,
        ]) + ([linker_depset] if is_linking_action and not experimental_use_cc_common_link else []),
    )

    # Register linkstamps when linking with rustc (when linking with
    # cc_common.link linkstamps are handled by cc_common.link itself).
    if not experimental_use_cc_common_link and crate_info.type in ("bin", "cdylib", "proc-macro"):
        # There is no other way to register an action for each member of a depset than
        # flattening the depset as of 2021-10-12. Luckily, usually there is only one linkstamp
        # in a build, and we only flatten the list on binary targets that perform transitive linking,
        # so it's extremely unlikely that this call to `to_list()` will ever be a performance
        # problem.
        for linkstamp in linkstamps.to_list():
            # The linkstamp output path is based on the binary crate
            # name and the input linkstamp path. This is to disambiguate
            # the linkstamp outputs produced by multiple binary crates
            # that depend on the same linkstamp. We use the same pattern
            # for the output name as the one used by native cc rules.
            out_name = "_objs/" + crate_info.output.basename + "/" + linkstamp.file().path[:-len(linkstamp.file().extension)] + "o"
            linkstamp_out = ctx.actions.declare_file(out_name)
            linkstamp_outs.append(linkstamp_out)
            cc_common.register_linkstamp_compile_action(
                actions = ctx.actions,
                cc_toolchain = cc_toolchain,
                feature_configuration = feature_configuration,
                source_file = linkstamp.file(),
                output_file = linkstamp_out,
                compilation_inputs = linkstamp.hdrs(),
                inputs_for_validation = nolinkstamp_compile_inputs,
                label_replacement = str(ctx.label),
                output_replacement = crate_info.output.path,
            )

    compile_inputs = depset(
        linkstamp_outs,
        transitive = [
            nolinkstamp_compile_inputs,
        ],
    )

    build_script_compile_inputs, out_dir, build_env_file, build_flags_files = _process_build_scripts(
        build_info = build_info,
        dep_info = dep_info,
        crate_type = crate_info.type,
        is_test = crate_info.is_test,
        include_link_flags = include_link_flags,
        include_transitive_data = not toolchain._incompatible_do_not_include_transitive_data_in_compile_inputs,
    )

    # TODO(parkmycar): Cleanup the handling of lint_files here.
    if lint_files:
        build_flags_files = depset(lint_files, transitive = [build_flags_files])

    # For backwards compatibility, we also check the value of the `rustc_env_files` attribute when
    # `crate_info.rustc_env_files` is not populated.
    build_env_files = crate_info.rustc_env_files if crate_info.rustc_env_files else getattr(files, "rustc_env_files", [])
    if build_env_file:
        build_env_files = list(build_env_files)
        build_env_files.append(build_env_file)
    compile_inputs = depset(build_env_files + lint_files, transitive = [build_script_compile_inputs, compile_inputs])
    return compile_inputs, out_dir, build_env_files, build_flags_files, linkstamp_outs, ambiguous_libs

def _will_emit_object_file(emit):
    for e in emit:
        if type(e) in ["tuple", "list"] and len(e) == 2:
            if e[0] == "obj":
                return True
        elif type(e) == "string" and (e == "obj" or e.startswith("obj=")):
            return True
    return False

def _supports_llvm_codegen(ctx, toolchain, crate_info):
    """Whether this crate can participate in distributed ThinLTO or IR profiling."""
    return (
        crate_info.type in ("bin", "lib", "rlib") and
        toolchain.target_arch not in ("wasm32", "wasm64") and
        not toolchain._bootstrapping and
        not is_no_std(ctx, toolchain, crate_info.is_test)
    )

def _fdo_flags(ctx, cc_toolchain, features, crate_type, use_cc_common_link):
    # --cs_fdo_instrument can be enabled without either ordinary FDO feature.
    if any([
        cc_common.is_enabled(feature_configuration = features, feature_name = name)
        for name in ("cs_fdo_instrument", "cs_fdo_optimize")
    ]):
        fail("{}: Rust FDO does not support context-sensitive profiling".format(ctx.label))
    if not any([
        cc_common.is_enabled(feature_configuration = features, feature_name = name)
        for name in ("fdo_instrument", "fdo_optimize")
    ]):
        return [], []
    if crate_type == "bin" and not use_cc_common_link:
        fail("{}: Rust FDO requires --@rules_rust//rust/settings:experimental_use_cc_common_link".format(ctx.label))
    if ctx.configuration.coverage_enabled:
        fail("{}: Rust FDO does not support coverage".format(ctx.label))

    variables, inputs = get_fdo_variables_and_inputs(
        cc_toolchain = cc_toolchain,
        fdo_context = cc_toolchain._fdo_context,
        feature_configuration = features,
        cpp_configuration = cc_toolchain._cpp_configuration,
    )
    if variables.get("fdo_instrument_path"):
        return ["-Cprofile-generate=" + variables["fdo_instrument_path"]], []

    # The helper can also return auxiliary inputs unrelated to IR profiling.
    for profile in inputs.to_list():
        if profile.path == variables.get("fdo_profile_path"):
            return [("-Cprofile-use=%s", profile)], [profile]
    fail("{}: Rust FDO requires --fdo_instrument or an indexed LLVM profile".format(ctx.label))

def _remove_codegen_units(flag):
    return None if flag.startswith("-Ccodegen-units") else flag

def _should_add_oso_prefix(toolchain):
    """Whether to add -oso_prefix to strip absolute paths from N_OSO entries.

    On macOS, ld64 embeds absolute paths in N_OSO stab entries which breaks
    build reproducibility. The -oso_prefix flag strips a prefix from these
    entries.

    Both Apple's ld64 and lld-macho support -oso_prefix. For indirect linker
    drivers (cc/clang), the flag is passed as -Wl,-oso_prefix,<prefix>.

    Args:
        toolchain (rust_toolchain): The current Rust toolchain.

    Returns:
        bool: True if -oso_prefix should be added.
    """
    if not toolchain.target_os.startswith(("mac", "darwin", "ios")):
        return False

    return True

def _extract_allowed_unstable_features_from_flags(rust_flags, all_allowed_unstable_features):
    other_flags = []
    for flag in rust_flags:
        if type(flag) == "string":
            if flag.startswith("-Zallow-features="):
                all_allowed_unstable_features.extend(flag.removeprefix("-Zallow-features=").split(","))
            else:
                other_flags.append(flag)
        else:
            # It's a tuple/list (format_string, File), or at least not a string.
            # We assume it's not a -Zallow-features flag.
            other_flags.append(flag)
    return other_flags

def _has_configured_token(tokens, output_root):
    # Files follow the action's layout. A Make variable next to a location
    # can still leave a configured path in a literal part of the same value.
    return any([type(t) == "string" and _has_configured_path(t, output_root) for t in tokens])

def _has_stable_stamp(value):
    # BazelWorkspaceStatusModule.isStableKey also accepts arbitrary STABLE_
    # keys. The first space separates a status key from its value.
    if "{BUILD_USER}" in value or "{BUILD_HOST}" in value or "{BUILD_EMBED_LABEL}" in value:
        return True
    for tail in value.split("{STABLE_")[1:]:
        key, close, _ = tail.partition("}")
        if close and " " not in key:
            return True
    return False

# Keep the original environment and disable mapping for this compilation
# (Rustc and RustcMetadata) if a location cannot be bound to a declared File,
# or if a generated location shares a variable with either of these cases:
# - A possible stable stamp when stamping is enabled. The resolver replaces
#   the whole value, including the configured path. Volatile stamps and
#   stable stamps in other variables are safe.
# - A newline in the key or value, or a value ending in CR or one or more
#   backslashes. The --env-file reader would change the record even with
#   mapping off.
#
# An absent stable key still triggers the fallback because analysis cannot
# inspect the workspace status file.
def can_defer_env(key, value, stamp):
    """Whether an environment entry can be moved into process_wrapper's --env-file."""
    if "\n" in key or "\n" in value or value.endswith(("\\", "\r")):
        return False
    return not (stamp and _has_stable_stamp(value))

def _rustc_env_locations(ctx, attr, crate_info, env, stamp, data_paths):
    """Return generated location tokens by key, or None to keep configured paths."""
    locations = {}
    expander = None
    output_root = ctx.bin_dir.path.partition("/")[0] + "/"
    for key, value in crate_info.rustc_env.items():
        # An inherited location has lost its label. Only the declaring
        # crate knows which file it names, so keep its configured path.
        if crate_info.wrapped_crate_type and key not in attr.rustc_env:
            if _has_configured_path(env[key], output_root):
                return None
            continue
        if "$(" not in value:
            continue
        expanded = env[key]
        if not has_location_expansion([value]):
            # Only the winning value matters for plain Make variables.
            if _has_configured_path(expanded, output_root):
                return None
            continue
        if expander == None:
            expander = location_expansion.make(ctx, data_paths)
        tokens = expander.tokens(value)
        if tokens == None or (_has_configured_token(tokens, output_root) and _has_configured_path(expanded, output_root)):
            return None

        # Source paths need no mapping. A later setting may also have won.
        if not location_expansion.matches_generated_value(tokens, expanded):
            continue
        if not can_defer_env(key, expanded, stamp):
            return None
        locations[key] = tokens
    return locations

def _args_map_bin_dir(file):
    """Extract `bazel-out/<config>/bin` from a File whose path lives in the configuration's bin directory.

    Evaluated at action-execution time so that Bazel's path mapping (`--experimental_output_paths=strip`) can
    rewrite the `<config>` segment to `cfg` before we slice it off.
    """
    return "/".join(file.path.split("/", 3)[:3])

def construct_arguments(
        *,
        ctx,
        attr,
        file,
        toolchain,
        cc_toolchain,
        feature_configuration,
        crate_info,
        dep_info,
        linkstamp_outs,
        ambiguous_libs,
        output_hash,
        rust_flags,
        out_dir,
        build_env_files,
        build_flags_files,
        tool_file,
        build_info = None,
        sysroot_anchor = None,
        rust_std = None,
        tool_flags = [],
        emit = ["link"],
        force_all_deps_direct = False,
        add_flags_for_binary = False,
        include_link_flags = True,
        remap_path_prefix = ".",
        use_json_output = False,
        build_metadata = False,
        depend_on_metadata = None,
        skip_expanding_rustc_env = False,
        require_explicit_unstable_features = False,
        always_use_param_file = False,
        inject_allow_features_guardrail = False,
        error_format = None,
        allowed_unstable_rust_features = None,
        link_std_dylib = None,
        runtime_libs = None,
        linker_plugin_lto = False,
        bin_link_flags = None,
        normalized_sources = None):
    """Builds an Args object containing common rustc flags

    Args:
        ctx (ctx): The rule's context object
        attr (struct): The attributes for the target. These may be different from ctx.attr in an aspect context.
        file (struct): A struct containing files defined in label type attributes marked as `allow_single_file`.
        toolchain (rust_toolchain): The current target's `rust_toolchain`
        cc_toolchain (CcToolchain): The CcToolchain for the current target.
        feature_configuration (FeatureConfiguration): Class used to construct command lines from CROSSTOOL features.
        crate_info (CrateInfo): The CrateInfo provider of the target crate
        normalized_sources (File, optional): Directory containing normalized compiler inputs.
        dep_info (DepInfo): The DepInfo provider of the target crate
        linkstamp_outs (list): Linkstamp outputs of native dependencies
        ambiguous_libs (dict): Ambiguous libs, see `_disambiguate_libs`
        output_hash (str): The hashed path of the crate root
        rust_flags (list or Args): Additional flags to pass to rustc. Accepts
            either a plain `list[str | (str, File)]` (folded into the main
            `rustc_flags` `Args` so flags intermix with the rest of the
            command line, with any `-Zallow-features=` entries extracted and
            merged with `unstable_rust_features_config`) or a
            `ctx.actions.args()` `Args` object (returned on the `args` struct
            as `extra_rustc_flags` and appended to `args.all` as a separate
            entry, since `Args` cannot be merged with one another). The
            `Args` form is opaque at analysis time, so any
            `-Zallow-features=` it carries passes through to rustc
            unchanged — callers that need it merged with
            `unstable_rust_features_config` should keep using the list form.
            Use the `Args` form when the caller needs `Args.add_all` features
            such as `map_each`. For individual `File`-derived flags that must
            be rewritten by Bazel path mapping, they can be passed as
            `(format_string, File)` tuples within the list form (e.g.
            `("-Zsplit-dwarf-out-dir=%s", dwo_outputs)`).
        out_dir (File, optional): The build script's output directory.
            When provided, the directory is handed to `process_wrapper`
            via an explicit `--out-dir <path>` arg sourced from a
            `File`-typed `Args` entry. `process_wrapper` then
            materializes `OUT_DIR=${exec_root}/<path>` in the child process's
            environment. Routing the path through a `File`-typed arg lets
            Bazel's path mapping (`--experimental_output_paths=strip`)
            rewrite it to the `bazel-out/cfg/bin/...` prefix at argv-
            expansion time when the action advertises
            `supports-path-mapping`. When omitted (or `None`), no
            `OUT_DIR` env var is set; callers (such as `rustdoc`) that
            need different `OUT_DIR` semantics—e.g. setting it from a
            `short_path` for actions that run from runfiles—can populate
            the returned `env` dict themselves.
        build_env_files (list): Files containing rustc environment variables, for instance from `cargo_build_script` actions.
        build_flags_files (depset): The output files of a `cargo_build_script` actions containing rustc build flags
        build_info (BuildInfo, optional): Direct build script supplying the crate's environment.
        tool_file (File): The tool to invoke (for example `toolchain.rustc`,
            `toolchain.rust_doc`, or `clippy_executable`). It is added to the
            `Args` as a `File` so Bazel's path mapping
            (`--experimental_output_paths=strip`) can rewrite its location.
        sysroot_anchor (File, optional): File whose directory to pass as `--sysroot`. Defaults to the generated sysroot.
        rust_std (depset, optional): Standard library files whose directories to pass with `-L`. Defaults to the generated stdlib.
        tool_flags (list, optional): Flags of the tool's own toolchain, such as
            `rustdoc_toolchain.extra_rustdoc_flags`, added after the `rust_toolchain`'s `extra_rustc_flags`
            and before `rust_flags`, so that targets and the command line can override them.
        emit (list): Values for the --emit flag to rustc.
        force_all_deps_direct (bool, optional): Whether to pass the transitive rlibs with --extern
            to the commandline as opposed to -L.
        add_flags_for_binary (bool, optional): Whether to add "bin" link flags to the command regardless of `emit` and `crate_type`.
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        remap_path_prefix (str, optional): A value used to remap `${pwd}`, `${exec_root}`, and `${output_base}` to.
            If set to None, no remapping will be applied. On macOS, also adds `-oso_prefix` to strip absolute paths
            from N_OSO linker entries.
        use_json_output (bool): Have rustc emit json and process_wrapper parse json messages to output rendered output.
        build_metadata (bool): Generate CLI arguments for a hollow .rlib.
        depend_on_metadata (bool, optional): Whether to use hollow .rlib files for dependencies.
            `True` for actions that only emit metadata, `False` to force objects even if metadata is
            available, `None` to infer it from the crate type.
        skip_expanding_rustc_env (bool): Whether to skip expanding CrateInfo.rustc_env_attr
        require_explicit_unstable_features (bool): Whether to require all unstable features to be explicitly opted in to using `-Zallow-features=...`.
        inject_allow_features_guardrail (bool): When True, inject `-Zallow-features=` alongside `-Zno-codegen` to prevent silent unstable-feature enablement via RUSTC_BOOTSTRAP=1. Disabled on nightly toolchains (where unstable features are already allowed by default) and when the user manages bootstrap/allow-features themselves; gated in rustc_compile_action.
        error_format (str, optional): Error format to pass to the `--error-format` command line argument. If set to None, uses the "_error_format" entry in `attr`.
        allowed_unstable_rust_features (list, optional): List of unstable Rust language features allowed for this target.
        link_std_dylib (bool, optional): Whether to dynamically link the Rust standard library using
            `--codegen=prefer-dynamic`. If None, use `toolchain._link_std_dylib` or `attr.link_std_dylib`.
        runtime_libs (depset[File], optional): Runtime libraries from the C++ toolchain
            selected for `crate_info.type`.
        linker_plugin_lto (bool): Whether to pass `-Clinker-plugin-lto` instead
            of the `//rust/settings:lto` flags.
        bin_link_flags (File, optional): Binary-scoped build-script arguments, selected by `cargo_bin_name`.

    Returns:
        tuple: A tuple of the following items
            - (struct): A struct of arguments used to run the `Rustc` action
                - process_wrapper_flags (Args): Arguments for the process wrapper
                - cargo_roots (dict): Cargo directory Files still requiring an input check
                - cargo_env_roots (tuple): Directories the Cargo environment may reference
                - dsymutil_files (depset[File]): Inputs for dsymutil, if added to PATH.
                - link_env_sources (dict): C++ action or SDK File supplying each generated linker environment value.
                - rustc_path (Args): Arguments for invoking rustc via the process wrapper
                - rustc_flags (Args): Rust flags for the Rust compiler
                - all (list): A list of all `Args` objects in the order listed above.
                    This is to be passed to the `arguments` parameter of actions
            - (dict): Common rustc environment variables
    """
    if build_metadata and not use_json_output:
        fail("build_metadata requires parse_json_output")

    if link_std_dylib == None:
        link_std_dylib = toolchain._link_std_dylib or getattr(attr, "link_std_dylib", False)

    output_dir = crate_info.output.dirname
    linker_script = getattr(file, "linker_script", None)

    env = _get_rustc_env(attr, toolchain, crate_info.name)

    # Wrapper args first
    process_wrapper_flags = ctx.actions.args()

    for build_env_file in build_env_files:
        process_wrapper_flags.add("--env-file", build_env_file)

    process_wrapper_flags.add_all(build_flags_files, before_each = "--arg-file")
    if bin_link_flags:
        process_wrapper_flags.add("--bin-arg-file", bin_link_flags)
        process_wrapper_flags.add("--cargo-bin-name", getattr(attr, "cargo_bin_name", "") or ctx.label.name)

    all_allowed_unstable_features = []
    if getattr(ctx.attr, "unstable_rust_features_config", None):
        all_allowed_unstable_features.extend(ctx.attr.unstable_rust_features_config[UnstableRustFeaturesInfo].unstable_rust_features_config(ctx.label))

    if allowed_unstable_rust_features != None:
        all_allowed_unstable_features.extend(allowed_unstable_rust_features)

    # Certain rust build processes expect to find files from the environment
    # variable `$CARGO_MANIFEST_DIR`. Examples of this include pest, tera,
    # asakuma.
    #
    # The compiler and by extension proc-macros see the current working
    # directory as the Bazel exec root. This is what `$CARGO_MANIFEST_DIR`
    # would default to but is often the wrong value (e.g. if the source is in a
    # sub-package or if we are building something in an external repository).
    # Hence, we need to set `CARGO_MANIFEST_DIR` explicitly.
    #
    # Since we cannot get the `exec_root` from starlark, we cheat a little and
    # use `${pwd}` which resolves the `exec_root` at action execution time.
    process_wrapper_flags.add("--subst", "pwd=${pwd}")
    process_wrapper_flags.add("--subst", "exec_root=${exec_root}")
    process_wrapper_flags.add("--subst", "output_base=${output_base}")

    if crate_info.root.is_source:
        # Both ctx.label.workspace_root and ctx.label.package are relative paths
        # and either can be empty strings. Avoid trailing/double slashes in the path.
        components = "${{pwd}}/{}/{}".format(ctx.label.workspace_root, ctx.label.package).split("/")
        env["CARGO_MANIFEST_DIR"] = "/".join([c for c in components if c])
    else:
        # transform_sources stages source inputs and compile_data under the binary
        # output tree whenever the crate has a generated input. Keep the manifest
        # directory next to those transformed inputs so proc macros can find them.
        # Derive the directory from a File so Bazel can apply path mapping.
        # `expand_directories = False` because rustdoc's `crate_info.output` is
        # a declared directory (the HTML tree) — we want its dirname, not its
        # contents.
        process_wrapper_flags.add_all(
            [crate_info.output],
            before_each = "--subst",
            format_each = "cargo_manifest_dir=%s",
            map_each = _get_dirname,
            expand_directories = False,
        )
        env["CARGO_MANIFEST_DIR"] = "${pwd}/${cargo_manifest_dir}"

    if out_dir != None:
        # Hand `OUT_DIR` to `process_wrapper` as an explicit
        # `--out-dir <path>` arg sourced from a `File`-typed `Args`
        # entry. `process_wrapper` then materializes
        # `OUT_DIR=${pwd}/<path>` in the child process's environment.
        # Bazel only rewrites argv strings that originate from `File`
        # objects, so this routing lets path mapping
        # (`--experimental_output_paths=strip`) rewrite the value to
        # the `bazel-out/cfg/bin/...` prefix when the action
        # advertises `supports-path-mapping`. Setting `OUT_DIR`
        # directly in the action's `env` dict would not work because
        # Bazel does not path-map env values.
        process_wrapper_flags.add_all(
            [out_dir],
            before_each = "--out-dir",
            expand_directories = False,
        )

    # A rustc-env value can relay a dependency's header. Use the script's
    # own tuple, even if it supplies no flags. User env files have no table.
    cargo_roots = {}
    cargo_env_roots = ()
    if bin_link_flags and getattr(build_info, "directive_path_roots", ()):
        _add_cargo_file_roots(process_wrapper_flags, cargo_roots, bin_link_flags, build_info.directive_path_roots)
    script_env = build_info.rustc_env if build_info else None
    if script_env:
        cargo_env_roots = getattr(build_info, "directive_path_roots", ())
        if cargo_env_roots:
            _add_cargo_file_roots(process_wrapper_flags, cargo_roots, script_env, cargo_env_roots)

    # Callers must supply layout-independent rustc_env_files. For the script's
    # own env and binary link arguments, require its portability guarantee.
    flags_support_path_mapping = not (script_env or bin_link_flags) or getattr(build_info, "directive_paths_are_portable", False)

    # Only link searches and cdylib arguments cross crate boundaries. Resolve
    # their ${out_dir} against the producing script before merging the flags.
    # Custom BuildInfo producers must use the same token even without mapping.
    # A key containing the producer's path may not exist in the reader's layout.
    if build_flags_files:
        # None distinguishes a file without a BuildInfo from one whose
        # producer has no OUT_DIR.
        owners = {f: None for f in build_flags_files.to_list()}
        infos = dep_info.transitive_build_infos.to_list()
        for info in infos:
            roots = getattr(info, "directive_path_roots", ())
            fields = ["link_search_paths", "cdylib_link_flags"]
            if info == build_info:
                fields.extend(["flags", "linker_flags"])
            for field in fields:
                flag_file = getattr(info, field, None)
                if flag_file not in owners:
                    continue
                if not getattr(info, "directive_paths_are_portable", False):
                    flags_support_path_mapping = False
                if owners[flag_file] == None:
                    owners[flag_file] = []
                if roots and field != "linker_flags":
                    _add_cargo_file_roots(process_wrapper_flags, cargo_roots, flag_file, roots)
                if info.out_dir:
                    owners[flag_file].append(info.out_dir)

        if cargo_roots:
            # _process_build_scripts includes these directories unconditionally.
            for info in infos:
                if info.out_dir in cargo_roots:
                    _add_cargo_root(process_wrapper_flags, info.out_dir, cargo_roots.pop(info.out_dir))

        for flag_file, directories in owners.items():
            if directories == None:
                flags_support_path_mapping = False
                continue

            # --out-dir covers direct-only files. Pass all owners of a shared
            # file so the wrapper can reject ambiguous uses of ${out_dir}.
            if directories == [out_dir]:
                continue
            for directory in directories:
                process_wrapper_flags.add("--arg-file-out-dir")
                process_wrapper_flags.add_all([flag_file, directory], expand_directories = False)

    # Arguments for launching the tool from the process wrapper. Add the tool as
    # a `File` so Bazel's path mapping can rewrite the location.
    rustc_path = ctx.actions.args()
    rustc_path.add("--")
    rustc_path.add(tool_file)

    # If we're emitting an object file, remove any `-Ccodegen-units=` flags.
    # The build rules expect to see a single object file, not the multiple
    # object files that are produced when `-Ccodegen-units` (with a setting
    # greater than 1) is used.
    map_flag = _remove_codegen_units if _will_emit_object_file(emit) else None

    # Rustc arguments
    rustc_flags = ctx.actions.args()
    rustc_flags.set_param_file_format("multiline")
    rustc_flags.use_param_file("@%s", use_always = always_use_param_file)
    root = (crate_info.root, crate_info.root_path)
    if normalized_sources:
        root = (normalized_sources, paths.join(_source_path(crate_info.root), crate_info.root_path).rstrip("/"))
    rustc_flags.add_all([root], map_each = _get_crate_root_path)
    rustc_flags.add(crate_info.name, format = "--crate-name=%s")
    rustc_flags.add(crate_info.type, format = "--crate-type=%s")

    if error_format == None:
        error_format = get_error_format(attr, "_error_format")

    if use_json_output:
        # If --error-format was set to json, we just pass the output through
        # Otherwise process_wrapper uses the "rendered" field.
        process_wrapper_flags.add("--rustc-output-format", "json" if error_format == "json" else "rendered")

        # Configure rustc json output by adding artifact notifications.
        # These are filtered out by process_wrapper.
        json = ["artifacts"]
        if error_format == "short":
            json.append("diagnostic-short")
        elif error_format == "human" and toolchain.target_os != "windows":
            # If the os is not windows, we can get colorized output.
            json.append("diagnostic-rendered-ansi")

        rustc_flags.add_joined(json, format_joined = "--json=%s", join_with = ",")

        error_format = "json"

    if build_metadata:
        # RUSTC_BOOTSTRAP=1 is set on the action env in rustc_compile_action,
        # required for -Zno-codegen on stable/beta rustc. -Zallow-features=
        # (empty list) blocks all #![feature(...)] attributes to prevent the
        # bootstrap env from silently enabling unstable language features in
        # user code. The latter is gated on inject_allow_features_guardrail,
        # which is False on nightly (unstable features already allowed) and
        # when the user manages bootstrap/allow-features themselves.
        rustc_flags.add("-Zno-codegen")
        if inject_allow_features_guardrail:
            rustc_flags.add("-Zallow-features=")
        if crate_info.rustc_rmeta_output:
            process_wrapper_flags.add("--output-file", crate_info.rustc_rmeta_output)
    elif crate_info.rustc_output:
        process_wrapper_flags.add("--output-file", crate_info.rustc_output)

    if not build_metadata and bool(crate_info.metadata) and inject_allow_features_guardrail:
        # Mirror the metadata action's -Zallow-features= so the bootstrap env
        # does not silently enable unstable language features on the full
        # compile. Gated on inject_allow_features_guardrail (computed in
        # rustc_compile_action via _user_manages_bootstrap).
        rustc_flags.add("-Zallow-features=")

    rustc_flags.add(error_format, format = "--error-format=%s")

    # Mangle symbols to disambiguate crates with the same name. Used for
    # rust_library (multiple versions of a crate) and rust_test (shares a
    # crate name with the underlying binary/library it tests).
    #
    # For final artifacts intended for distribution outside of Bazel, such as
    # rust_binary, rust_static_library and rust_shared_library, output_hash
    # is None and these flags are not added.
    if output_hash:
        rustc_flags.add(output_hash, format = "--codegen=metadata=-%s")
        rustc_flags.add(output_hash, format = "--codegen=extra-filename=-%s")

    if output_dir:
        # Emit `--out-dir=<place-to-put-outputs>`. Semantics depend on whether
        # `crate_info.output` is a file (rustc: rlib/binary) or a directory
        # (rustdoc: HTML tree):
        #   - File output -> the containing directory (`.dirname`); rustc writes
        #     the file there.
        #   - Directory output -> the directory path itself (`.path`); rustdoc
        #     writes its HTML tree into it.
        # Routing through `add_all([crate_info.output], map_each=...)` lets Bazel
        # path mapping (`--experimental_output_paths=strip`) rewrite the value
        # at execution time. `expand_directories = False` so directory-typed
        # outputs pass through as a single argv entry.
        rustc_flags.add_all(
            [crate_info.output],
            map_each = _get_out_dir_path,
            format_each = "--out-dir=%s",
            expand_directories = False,
        )

    compilation_mode = get_compilation_mode_opts(ctx, toolchain)
    rustc_flags.add(compilation_mode.opt_level, format = "--codegen=opt-level=%s")
    rustc_flags.add(compilation_mode.debug_info, format = "--codegen=debuginfo=%s")
    rustc_flags.add(compilation_mode.strip_level, format = "--codegen=strip=%s")

    # For determinism to help with build distribution and such
    if remap_path_prefix != None:
        if toolchain._bootstrapping:
            # rustc resolves cwd itself, so bootstrap response files need no
            # placeholder substitution to remap source paths in crate metadata.
            rustc_flags.add(remap_path_prefix, format = "-Zremap-cwd-prefix=%s")
        else:
            # `--remap-path-prefix` flags are applied in reverse order. We need to
            # specify the outermost directory (output_base) first, so that it's
            # remapped last. Otherwise we can end up with a partial rewrite where
            # "/path/to/output_base/execroot" becomes "./execroot" rather than ".".
            rustc_flags.add("--remap-path-prefix=${output_base}=%s" % remap_path_prefix)
            rustc_flags.add("--remap-path-prefix=${pwd}=%s" % remap_path_prefix)
            rustc_flags.add("--remap-path-prefix=${exec_root}=%s" % remap_path_prefix)

    emit_without_paths = []
    redirect_link_to_metadata = build_metadata and crate_info.metadata != None
    for kind in emit:
        if kind == "link" and redirect_link_to_metadata:
            # -Zno-codegen --emit=link writes lib<name>.rlib by default, which would
            # collide with the full action's output; redirect to the hollow path.
            rustc_flags.add(crate_info.metadata, format = "--emit=link=%s")
        elif kind == "link" and crate_info.type == "bin":
            rustc_flags.add(crate_info.output, format = "--emit=link=%s")
        elif type(kind) in ["tuple", "list"] and len(kind) == 2:
            # 'kind' is a (string, File) tuple/list. Passing the File object directly to
            # Args.add allows Bazel to perform path mapping on the path.
            rustc_flags.add(kind[1], format = "--emit=" + kind[0] + "=%s")
        else:
            emit_without_paths.append(kind)

    if emit_without_paths:
        rustc_flags.add_joined(emit_without_paths, format_joined = "--emit=%s", join_with = ",")
    if error_format != "json":
        # Color is not compatible with json output.
        rustc_flags.add("--color=always")
    rustc_flags.add(toolchain.target_flag_value, format = "--target=%s")
    if hasattr(attr, "crate_features"):
        rustc_flags.add_all(getattr(attr, "crate_features"), before_each = "--cfg", format_each = 'feature="%s"')
    if linker_script:
        rustc_flags.add(linker_script, format = "--codegen=link-arg=-T%s")

    # Tell Rustc where to find the standard library (or libcore). Use the
    # underlying `File`s with a `map_each` so Bazel's path mapping
    # (`--experimental_output_paths=strip`) can rewrite the dirnames.
    rustc_flags.add_all(
        rust_std if rust_std != None else toolchain.rust_std,
        before_each = "-L",
        map_each = _get_dirname,
        uniquify = True,
    )

    # Gather data path from crate_info since it is inherited from real crate for rust_doc and rust_test
    # Deduplicate data paths due to https://github.com/bazelbuild/bazel/issues/14681
    data_paths = depset(direct = getattr(attr, "data", []), transitive = [crate_info.compile_data_targets]).to_list()

    add_edition_flags(rustc_flags, crate_info)

    if linker_plugin_lto:
        rustc_flags.add("-Clinker-plugin-lto")
    else:
        rustc_flags.add_all(construct_lto_arguments(ctx, toolchain, crate_info))
    _add_codegen_units_flags(toolchain, emit, rustc_flags)

    # Use linker_type to determine whether to use direct or indirect linker invocation
    # If linker_type is not explicitly set, infer from which linker is actually being used
    ld_is_direct_driver = False

    # Windows GNU rlibs can also contain raw-dylib imports.
    if toolchain.target_os == "windows" and toolchain.target_abi == "gnu" and toolchain.dlltool:
        rustc_flags.add(toolchain.dlltool, format = "--codegen=dlltool=%s")

    dsymutil_files = depset()
    link_env_sources = {}
    env_before_overrides = None

    # Link!
    if ("link" in emit and crate_info.type not in ["rlib", "lib"]) or add_flags_for_binary:
        if toolchain.dsymutil and not build_metadata and (
            ("link" in emit and crate_info.type != "staticlib") or
            (add_flags_for_binary and include_link_flags)
        ):
            # rustc invokes dsymutil by name. Pass its File through Args so
            # Bazel maps the directory before process_wrapper sets PATH.
            process_wrapper_flags.add_all(
                [toolchain.dsymutil],
                before_each = "--prepend-path",
                map_each = _get_dirname,
            )
            dsymutil_files = toolchain.dsymutil_files

        # Rust's built-in linker can handle linking wasm files. We don't want to attempt to use the cc
        # linker since it won't understand.
        compilation_mode = ctx.var["COMPILATION_MODE"]
        if toolchain.target_arch not in ("wasm32", "wasm64"):
            if output_dir:
                use_pic = should_use_pic(
                    cc_toolchain = cc_toolchain,
                    feature_configuration = feature_configuration,
                    crate_type = crate_info.type,
                    compilation_mode = compilation_mode,
                    toolchain = toolchain,
                )
                rpath_runtime_libs = runtime_libs if crate_info.type in ["dylib", "cdylib"] else None
                rpaths = _compute_rpaths(
                    toolchain,
                    output_dir,
                    dep_info,
                    use_pic,
                    link_std_dylib,
                    output_file = crate_info.output,
                    workspace_name = ctx.workspace_name,
                    dynamic_runtime_libs = rpath_runtime_libs,
                )
            else:
                rpaths = depset()

            linker_config = _get_linker_config(
                ctx,
                crate_info.type,
                toolchain,
                cc_toolchain,
                feature_configuration,
                rpaths,
                add_flags_for_binary = add_flags_for_binary,
            )

            ld_is_direct_driver = linker_config.is_direct_driver
            link_env = _get_cc_env(linker_config)
            env.update(link_env)
            link_env_sources = {key: linker_config for key in link_env}

            # XcodeLocalEnvProvider adds SDKROOT when APPLE_SDK_PLATFORM is set.
            if "APPLE_SDK_PLATFORM" not in link_env:
                cc_sdkroot = link_env.get("SDKROOT")
                if cc_sdkroot == None and cc_toolchain:
                    compile_variables = cc_common.create_compile_variables(
                        feature_configuration = feature_configuration,
                        cc_toolchain = cc_toolchain,
                    )
                    compile_config = struct(
                        feature_configuration = feature_configuration,
                        action_name = ACTION_NAMES.c_compile,
                        variables = compile_variables,
                    )
                    cc_sdkroot = _get_cc_env(compile_config).get("SDKROOT")
                    if cc_sdkroot:
                        env["SDKROOT"] = cc_sdkroot
                        link_env_sources["SDKROOT"] = compile_config
                if not cc_sdkroot:
                    sdkroot = _apple_sdkroot(attr)
                    if sdkroot:
                        env["SDKROOT"] = "${pwd}/" + sdkroot.path
                        link_env_sources["SDKROOT"] = sdkroot

            # Keep later assignments separate. Even a byte-identical override
            # must prevent the C++ getter from supplying the value at execution.
            env_before_overrides = env
            env = {}

            # Only expand C++ linker arguments during analysis when the target
            # or an explicit --linkopt selects an Apple deployment target.
            if toolchain.target_os in _APPLE_DEPLOYMENT_TARGET_ENV or apple_deployment_target_env(get_cc_user_link_flags(ctx)):
                for key, value in apple_deployment_target_env(_get_linker_args(linker_config)).items():
                    if key not in ctx.configuration.default_shell_env:
                        env[key] = value

            rustc_flags.add_all(
                [linker_config],
                map_each = _get_linker_path,
                format_each = "--codegen=linker=%s",
            )

            # Split link args into individual "--codegen=link-arg=" flags to handle nested spaces.
            # Additional context: https://github.com/rust-lang/rust/pull/36574
            rustc_flags.add_all(
                [linker_config],
                map_each = _get_linker_args,
                format_each = "--codegen=link-arg=%s",
            )

            if remap_path_prefix != None and _should_add_oso_prefix(
                toolchain,
            ):
                if ld_is_direct_driver:
                    rustc_flags.add("--codegen=link-arg=-oso_prefix")
                    rustc_flags.add("--codegen=link-arg=.")
                else:
                    rustc_flags.add("--codegen=link-arg=-Wl,-oso_prefix,.")

        # rustdoc tests compile doctest binaries through rustdoc instead of
        # rustc. That frontend accepts native libraries as linker args, not
        # rustc's `-lstatic`/`-ldylib` forms.
        link_libraries_as_link_args = add_flags_for_binary and include_link_flags and not emit
        native_link_crate_type = crate_info.type
        if link_libraries_as_link_args and native_link_crate_type in ["lib", "rlib"]:
            native_link_crate_type = "bin"

        _add_native_link_flags(
            rustc_flags,
            dep_info,
            linkstamp_outs,
            ambiguous_libs,
            native_link_crate_type,
            toolchain,
            cc_toolchain,
            feature_configuration,
            compilation_mode,
            ld_is_direct_driver,
            include_link_flags = include_link_flags,
            link_libraries_as_link_args = link_libraries_as_link_args,
            runtime_libs = runtime_libs,
        )

        # On macOS, set the dylib install name to @rpath/<basename> so that
        # consumers find it via RPATH rather than the exec-root build path.
        if crate_info.type == "dylib" and toolchain.target_os in ["macos", "darwin"]:
            rustc_flags.add("--codegen=link-arg=-Wl,-install_name,@rpath/" + crate_info.output.basename)

    use_metadata = _depend_on_metadata(crate_info, depend_on_metadata)

    # These always need to be added, even if not linking this crate.
    add_crate_link_flags(
        rustc_flags,
        dep_info,
        force_all_deps_direct,
        use_metadata,
    )

    needs_extern_proc_macro_flag = _is_proc_macro(crate_info) and crate_info.edition != "2015"
    if needs_extern_proc_macro_flag:
        rustc_flags.add("--extern")
        rustc_flags.add("proc_macro")

    # Use Bazel's standard instrumentation filter (--instrumentation_filter)
    # so that only targets matching the filter get instrumented, consistent
    # with how coverage works for other languages (Java, C++).
    # For rust_test targets with a `crate` attribute, also check if the
    # underlying crate should be instrumented. Rust compiles the crate
    # sources directly into the test binary, so the test must be built
    # with -Cinstrument-coverage for the crate's code to produce coverage.
    is_coverage_instrumented = ctx.coverage_instrumented()
    if not is_coverage_instrumented and crate_info.is_test and hasattr(ctx.attr, "crate") and ctx.attr.crate:
        is_coverage_instrumented = ctx.coverage_instrumented(ctx.attr.crate)
    if toolchain.coverage_supported and ctx.configuration.coverage_enabled and is_coverage_instrumented:
        # https://doc.rust-lang.org/rustc/instrument-coverage.html
        rustc_flags.add("--codegen=instrument-coverage")

        # Crates with generated sources are compiled from the output tree
        # (see `transform_sources`), so the coverage mapping records their
        # files with a `bazel-out/<config>/bin/` prefix. Bazel's lcov
        # merger silently drops all coverage for such crates, so we remap
        # the prefix away. The prefix is derived from the crate's own
        # output File (rather than `ctx.bin_dir`) so that Bazel's path
        # mapping (`--experimental_output_paths=strip`) can rewrite the
        # `<config>` segment to `cfg` before the value reaches rustc —
        # `ctx.bin_dir` is a `root`, not a `File`, and is not subject to
        # path-mapping rewriting. Skipped for rustdoc (which passes
        # `remap_path_prefix=None`), since rustdoc only supports
        # `--remap-path-prefix` behind `-Zunstable-options`.
        if remap_path_prefix != None:
            rustc_flags.add_all(
                [crate_info.output],
                format_each = "--remap-path-prefix=%s/=",
                map_each = _args_map_bin_dir,
            )

    if normalized_sources:
        # rustc tries the last remap first. Strip the full directory before
        # the coverage remap can strip just the bazel-out prefix.
        rustc_flags.add_all(
            [normalized_sources],
            format_each = "--remap-path-prefix=%s/=",
            expand_directories = False,
        )

    if link_std_dylib:
        rustc_flags.add("--codegen=prefer-dynamic")

    # Make bin crate data deps available to tests.
    for data in getattr(attr, "data", []):
        if rust_common.crate_info in data:
            dep_crate_info = data[rust_common.crate_info]
            if dep_crate_info.type == "bin":
                # Trying to make CARGO_BIN_EXE_{} canonical across platform by strip out extension if exists
                env_basename = dep_crate_info.output.basename[:-(1 + len(dep_crate_info.output.extension))] if len(dep_crate_info.output.extension) > 0 else dep_crate_info.output.basename
                env["CARGO_BIN_EXE_" + env_basename] = dep_crate_info.output.short_path

    # Add environment variables from the Rust toolchain.
    env.update(toolchain.env)

    # Update environment with user provided variables.
    if skip_expanding_rustc_env:
        env.update(crate_info.rustc_env)
    else:
        # rust_test(crate = ...) inherits already expanded values. Expand
        # only test-authored overrides in the test's label context.
        rustc_env = crate_info.rustc_env
        if crate_info.wrapped_crate_type:
            env.update(rustc_env)
            rustc_env = attr.rustc_env
        env.update(expand_dict_value_locations(
            ctx,
            rustc_env,
            data_paths,
            {},
        ))

    # Ensure the sysroot is set for the target platform. Compute the dirname
    # from the underlying `sysroot_anchor` `File` via `map_each` so Bazel's
    # path mapping can rewrite it.
    if toolchain._toolchain_generated_sysroot:
        rustc_flags.add_all(
            [sysroot_anchor or toolchain.sysroot_anchor],
            map_each = _get_dirname,
            format_each = "--sysroot=%s",
        )

    if toolchain._rename_first_party_crates:
        env["RULES_RUST_THIRD_PARTY_DIR"] = toolchain._third_party_dir

    # extra_rustc_env applies to the target configuration, not the exec configuration.
    if hasattr(ctx.attr, "_extra_rustc_env") and not is_exec_configuration(ctx):
        env.update(ctx.attr._extra_rustc_env[ExtraRustcEnvInfo].extra_rustc_env)

    if hasattr(ctx.attr, "_extra_exec_rustc_env") and is_exec_configuration(ctx):
        env.update(ctx.attr._extra_exec_rustc_env[ExtraExecRustcEnvInfo].extra_exec_rustc_env)

    # Needed for bzlmod-aware runfiles resolution.
    env["REPOSITORY_NAME"] = ctx.label.workspace_name

    if env_before_overrides != None:
        # Scalars and source paths can stay in the action environment.
        # Only the owning getter or File can supply a mapped spelling.
        output_root = ctx.bin_dir.path.partition("/")[0] + "/"
        link_env_sources = {
            key: source
            for key, source in link_env_sources.items()
            if key not in env and (not source.is_source if type(source) == "File" else output_root in env_before_overrides[key].replace("\\", "/"))
        }
        env = env_before_overrides | env

    if toolchain._bootstrapping and remap_path_prefix != None:
        # -Zremap-cwd-prefix is unstable. Respect explicit RUSTC_BOOTSTRAP values;
        # otherwise limit the opt-in to this bootstrap crate.
        env.setdefault("RUSTC_BOOTSTRAP", ctx.configuration.default_shell_env.get("RUSTC_BOOTSTRAP", crate_info.name))

    # Strip any `-Zallow-features=` entries out of the toolchain's extra
    # rustc flags into `all_allowed_unstable_features` and, when
    # `unstable_rust_features_config` is configured to a concrete list,
    # re-emit a single deduplicated `-Zallow-features=<merged>` arg so
    # the union of toolchain-wide, target-level, and config-level
    # features is enforced. When the config is unset or `__all__`,
    # stripped features are silently dropped — matching the historical
    # behavior where `__all__` (or no config) means "no restriction".
    extra_rustc_flags = _extract_allowed_unstable_features_from_flags(
        collect_extra_rustc_flags(ctx, toolchain, crate_info.root, crate_info.type),
        all_allowed_unstable_features,
    )
    if getattr(ctx.attr, "unstable_rust_features_config", None) and not "__all__" in all_allowed_unstable_features:
        deduped_allowed = {f: None for f in all_allowed_unstable_features}.keys()
        extra_rustc_flags.append("-Zallow-features=" + ",".join(deduped_allowed))

        # require_explicit_unstable_features makes no sense when all features are allowed anyway
        if require_explicit_unstable_features:
            process_wrapper_flags.add("--require-explicit-unstable-features", "true")
    rustc_flags.add_all(extra_rustc_flags, map_each = map_flag)
    rustc_flags.add_all(tool_flags, map_each = map_flag)

    if is_no_std(ctx, toolchain, crate_info.is_test):
        rustc_flags.add('--cfg=feature="no_std"')

    # Add user-provided `rust_flags` last, so they can override the flags above,
    # but before the target-provided authored_rustc_flags.
    #
    # `rust_flags` is either a plain `list[str | (format_string, File)]` or a
    # `ctx.actions.args()` `Args` object.
    #
    # - Lists are folded into the main `rustc_flags` `Args` here, with any
    #   `-Zallow-features=` entries extracted into
    #   `all_allowed_unstable_features` so they can be merged with
    #   `unstable_rust_features_config` and re-emitted as a single arg below.
    #
    # - `Args` inputs cannot be merged with another `Args` and are opaque at
    #   analysis time, so we capture the caller's `Args` here and append it as a
    #   separate entry in `args.all` (after the main `rustc_flags` `Args`,
    #   consistent with the existing "later flags win" semantics). Any
    #   `-Zallow-features=` baked into an `Args` value passes through to rustc
    #   unchanged — callers that need it merged with
    #   `unstable_rust_features_config` should keep using the list form.
    rust_flags_args = None
    if type(rust_flags) == "Args":
        rust_flags_args = rust_flags
    elif rust_flags:
        for flag in _extract_allowed_unstable_features_from_flags(rust_flags, all_allowed_unstable_features):
            if type(flag) in ["tuple", "list"] and len(flag) == 2:
                rustc_flags.add_all(
                    [flag[1]],
                    format_each = flag[0],
                    expand_directories = False,
                )
            else:
                if map_flag:
                    flag = map_flag(flag)
                if flag != None:
                    rustc_flags.add(flag)

    # Add target specific flags last, so they can override previous flags
    authored_rustc_flags = getattr(attr, "rustc_flags", [])
    unmapped_location = False
    if any(["$(" in flag for flag in authored_rustc_flags]):
        output_root = ctx.bin_dir.path.partition("/")[0] + "/"
        expander = location_expansion.make(ctx, data_paths)
        for flag in authored_rustc_flags:
            tokens = expander.tokens(flag)
            if tokens == None:
                # Preserve the original expansion if Bazel selected a path
                # that we cannot associate with a declared File.
                unmapped_location = True
                tokens = expand_list_element_locations(ctx, [flag], data_paths, {})

            # Filtering only depends on the prefix before the first path.
            if not map_flag or map_flag(tokens[0]) != None:
                if "$(" in flag and _has_configured_token(tokens, output_root):
                    unmapped_location = True
                rustc_flags.add_joined(tokens, join_with = "", expand_directories = False)
    else:
        rustc_flags.add_all(expand_list_element_locations(ctx, authored_rustc_flags, data_paths, {}), map_each = map_flag)

    # Create a struct which keeps the arguments separate so each may be tuned or
    # replaced where necessary. `Args` objects cannot be merged with one
    # another, so a caller-supplied `rust_flags` `Args` lives on the
    # struct as `extra_rustc_flags` and is appended to `all` so it
    # survives independently end-to-end.
    all_args = [process_wrapper_flags, rustc_path, rustc_flags]
    if rust_flags_args != None:
        all_args.append(rust_flags_args)

    args = struct(
        process_wrapper_flags = process_wrapper_flags,
        data_paths = data_paths,
        cargo_roots = cargo_roots,
        cargo_env_roots = cargo_env_roots,
        dsymutil_files = dsymutil_files,
        link_env_sources = link_env_sources,
        rustc_path = rustc_path,
        rustc_flags = rustc_flags,
        extra_rustc_flags = rust_flags_args,
        flags_support_path_mapping = flags_support_path_mapping and not unmapped_location,
        all = all_args,
    )

    return args, env

def _add_cargo_file_roots(flags, slots, file, roots):
    # A position is local to the producing file. All records for the same
    # directory File share a single action-local ID across env and searches.
    ids = [slots.setdefault(f, str(len(slots))) for f in roots]
    flags.add("--cargo-file-roots", file)
    flags.add(",".join(ids))

def _add_cargo_root(flags, root, index):
    flags.add_all(
        [root],
        before_each = "--cargo-root",
        format_each = "input:" + index + ":%s",
        expand_directories = False,
    )

def bind_cargo_paths(args, inputs, outputs, tools, compile_data = []):
    """Resolve Cargo directories using this action's exact inputs.

    Args:
        args (struct): Result of construct_arguments for this action.
        inputs (depset): Final action inputs.
        outputs (list): Action outputs that could overlap an absent path.
        tools (list): Explicit tool and executable Files.
        compile_data (list): Direct inputs after source staging, when available.
    """
    if args.cargo_roots:
        bind_cargo_roots(
            args.process_wrapper_flags,
            args.cargo_roots,
            compile_data,
            depset(tools, transitive = [inputs]),
            outputs,
            args.cargo_env_roots,
        )

def _flag_is_allow_features(argv, index):
    """Returns True if the flag at argv[index] is a -Zallow-features flag.

    Handles three forms rustc accepts:
    - "-Zallow-features=..."
    - "-Zallow-features" followed by the value in the next token
    - "-Z" followed by "allow-features[=...]" in the next token
    """
    flag = argv[index]
    if flag == "-Zallow-features" or flag.startswith("-Zallow-features="):
        return True
    if flag == "-Z" and index + 1 < len(argv):
        next_tok = argv[index + 1]
        if next_tok == "allow-features" or next_tok.startswith("allow-features="):
            return True
    return False

def _user_manages_bootstrap(ctx, attr, env_before_inject, collected_extra_flags):
    """Return True if the user has set RUSTC_BOOTSTRAP or -Zallow-features themselves.

    When True, rules_rust skips auto-injecting both RUSTC_BOOTSTRAP=1 and
    -Zallow-features= for this target, treating the user's configuration as
    authoritative.
    """
    if "RUSTC_BOOTSTRAP" in env_before_inject:
        return True

    attr_flags = getattr(attr, "rustc_flags", []) or []
    for i in range(len(attr_flags)):
        if _flag_is_allow_features(attr_flags, i):
            return True

    for i in range(len(collected_extra_flags)):
        if _flag_is_allow_features(collected_extra_flags, i):
            return True

    return False

def collect_extra_rustc_flags(ctx, toolchain, crate_root, crate_type):
    """Gather all 'extra' rustc flags from the target's attributes and toolchain.

    Args:
        ctx (ctx): The current rule's context object.
        toolchain (rust_toolchain): The current Rust toolchain.
        crate_root (File): The root file of the crate.
        crate_type (str): The crate type.

    Returns:
        List[str]: Extra rustc flags.
    """
    flags = []

    if crate_type in toolchain.extra_rustc_flags_for_crate_types.keys():
        flags.extend(toolchain.extra_rustc_flags_for_crate_types[crate_type])

    flags.extend(collect_configuration_rustc_flags(ctx, toolchain))

    if hasattr(ctx.attr, "_per_crate_rustc_flag") and not is_exec_configuration(ctx):
        per_crate_rustc_flags = ctx.attr._per_crate_rustc_flag[PerCrateRustcFlagsInfo].per_crate_rustc_flags
        flags.extend(_collect_per_crate_rustc_flags(ctx, crate_root, per_crate_rustc_flags))

    return flags

def collect_configuration_rustc_flags(ctx, toolchain):
    """Gather configuration-wide flags without assuming a consumer crate.

    Args:
        ctx (ctx): The current rule's context object.
        toolchain (rust_toolchain): The current Rust toolchain.

    Returns:
        List[str]: Toolchain and available build-setting flags, in compiler order.
    """
    flags = []
    is_exec = is_exec_configuration(ctx)

    flags.extend(toolchain.extra_exec_rustc_flags if is_exec else toolchain.extra_rustc_flags)

    if hasattr(ctx.attr, "_extra_rustc_flags") and not is_exec:
        flags.extend(ctx.attr._extra_rustc_flags[ExtraRustcFlagsInfo].extra_rustc_flags)

    if hasattr(ctx.attr, "_extra_rustc_flag") and not is_exec:
        flags.extend(ctx.attr._extra_rustc_flag[ExtraRustcFlagsInfo].extra_rustc_flags)

    if hasattr(ctx.attr, "_extra_exec_rustc_flags") and is_exec:
        flags.extend(ctx.attr._extra_exec_rustc_flags[ExtraExecRustcFlagsInfo].extra_exec_rustc_flags)

    if hasattr(ctx.attr, "_extra_exec_rustc_flag") and is_exec:
        flags.extend(ctx.attr._extra_exec_rustc_flag[ExtraExecRustcFlagsInfo].extra_exec_rustc_flags)

    return flags

def _has_configured_path(value, output_root):
    # A $(location) may come from genfiles or a different configuration.
    # A literal mapped prefix in --remap-path-prefix is already portable.
    return output_root in value.replace("\\", "/").replace(output_root + "cfg/", "")

def has_generated_rustc_flags(flags, toolchain):
    """Checks for configured paths in already expanded Rust toolchain flags.

    Args:
        flags (list[str]): Extra flags passed to rustc.
        toolchain: The Rust toolchain that expanded the flags.

    Returns:
        bool: Whether a flag contains a configured output path.
    """

    output_root = toolchain.sysroot_anchor.root.path.partition("/")[0] + "/"
    return any([_has_configured_path(flag, output_root) for flag in flags])

def collect_cfg_query_rustc_flags(ctx, toolchain):
    """Prepare configuration-wide flags for rustc's source-free cfg query.

    Args:
        ctx (ctx): The current rule's context object.
        toolchain (rust_toolchain): The current Rust toolchain.

    Returns:
        List[str]: Query flags, retaining the configuration's compiler order.
    """

    # No crate features are used by this query. Reuse compilation's extraction
    # without re-emitting a feature allowlist for a nonexistent crate.
    flags = _extract_allowed_unstable_features_from_flags(
        collect_configuration_rustc_flags(ctx, toolchain),
        [],
    )

    # Diagnostic presentation does not affect cfg stdout. Compilation may force
    # JSON independently of the display setting; this query has no such context.
    query_flags = []
    skip_value = False
    for flag in flags:
        if skip_value:
            skip_value = False
        elif flag in ["--json", "--error-format"]:
            skip_value = True
        elif not flag.startswith(("--json=", "--error-format=")):
            query_flags.append(flag)
    return query_flags

def setup_zself_profile(ctx, crate_info):
    """Sets up rustc self-profiling if enabled by zself_profile_events.

    Args:
        ctx (ctx): The current rule's context object.
        crate_info (CrateInfo): The CrateInfo provider of the target crate.

    Returns:
        tuple: A tuple containing:
            - File: The declared self-profile directory, or None if disabled.
            - list[str | (str, File)]: The self-profile flags to pass to rustc.
    """
    if not getattr(ctx.attr, "zself_profile_events", None) or UnstableSelfProfileInfo not in ctx.attr.zself_profile_events:
        return None, []

    events_info = ctx.attr.zself_profile_events[UnstableSelfProfileInfo].events

    is_self_profile_enabled = False
    event_types_to_use = None

    # Check if the current crate matches any of the specified prefix filters.
    # Matching works by comparing against the target's label or its execution path.
    for pattern, event_types in events_info:
        if matches_prefix_filter(ctx.label, crate_info.root.path, pattern):
            is_self_profile_enabled = True
            event_types_to_use = event_types
            break

    if not is_self_profile_enabled:
        return None, []

    profiling_dir = ctx.actions.declare_directory(crate_info.output.basename + "_self-profile", sibling = crate_info.output)

    profiling_flags = [("-Zself-profile=%s", profiling_dir)]
    if event_types_to_use:
        profiling_flags.append("-Zself-profile-events=%s" % event_types_to_use)

    return profiling_dir, profiling_flags

def _source_path(src):
    return "external/" + src.short_path[3:] if src.short_path.startswith("../") else src.short_path

def _copy_input(src):
    return ["copy", src.path, _source_path(src)]

def _normalize_input(src):
    return ["normalize", src.path, _source_path(src)]

def _normalize_sources(ctx, normalizer, srcs, compile_data):
    output = ctx.actions.declare_directory(ctx.label.name + "_normalized")
    args = ctx.actions.args()
    args.add_all([output], expand_directories = False)
    args.add_all(srcs, map_each = _normalize_input)
    args.add_all(compile_data, map_each = _copy_input)
    args.use_param_file("%s", use_always = True)
    args.set_param_file_format("multiline")
    ctx.actions.run(
        executable = normalizer[DefaultInfo].files_to_run,
        arguments = [args],
        inputs = depset(transitive = [srcs, compile_data]),
        outputs = [output],
        mnemonic = "RustNormalizeSources",
        progress_message = "Normalizing production Rust sources for %{label}",
        execution_requirements = {"supports-path-mapping": ""},
    )
    return output

def _volatile_substitutions(status):
    """Fill the status lines requested by RustStampEnv."""

    # Braces can create new placeholders in later substitutions. A trailing
    # backslash can join consecutive lines in the wrapper's status reader.
    # In either case keep the original ordered stream. The other template
    # lines remain identity substitutions. A marker occupies a line by
    # itself, so no "key value" record can be mistaken for one.
    full = "".join([k + " " + status[k] + "\n" for k in sorted(status)])
    for key, value in status.items():
        if "{" in key or "}" in key or "{" in value or "}" in value or value.endswith("\\"):
            return {"\nALL\n": full, "\nIF_COMPLEX\n": full}
    return {"\nALL\n": full, "\nIF_COMPLEX\n": ""} | {"{" + k + "}": v for k, v in status.items()}

def rustc_compile(
        *,
        ctx,
        attr,
        rust_toolchain,
        tool_file,
        allow_path_mapping = False,
        rust_flags = [],
        output_hash = None,
        force_all_deps_direct = False,
        crate_info_dict = None,
        skip_expanding_rustc_env = False,
        include_coverage = True,
        allowed_unstable_rust_features = None,
        extra_named_deps = None,
        file = None,
        files = None,
        toolchain = "@rules_rust//rust:toolchain_type",
        env = None,
        mnemonic = "Rustc",
        metadata_mnemonic = "RustcMetadata",
        progress_message = None,
        metadata_progress_message = None,
        stripped_binary = None,
        dwp_file = None):
    """Create and run a rustc compile action based on the current rule's attributes

    Args:
        ctx (ctx): The rule's context object
        attr (struct): Attributes to use for the rust compile action
        rust_toolchain (rust_toolchain): The current `rust_toolchain`
        tool_file (File): The rustc-like executable to invoke.
        allow_path_mapping (bool): Whether the caller supports mapped compiler paths.
        output_hash (str, optional): The hashed path of the crate root. Defaults to None.
        rust_flags (list, optional): Additional flags to pass to rustc. Defaults to [].
        force_all_deps_direct (bool, optional): (deprecated) Whether to pass the transitive rlibs with --extern
            to the commandline as opposed to -L. Aspects and extensions that need this should maintain an
            explicit depset of named dependencies and pass it via `extra_named_deps` instead.
        crate_info_dict: A mutable dict used to create CrateInfo provider
        skip_expanding_rustc_env (bool, optional): Whether to expand CrateInfo.rustc_env
        include_coverage (bool, optional): Whether to generate coverage information or not.
        allowed_unstable_rust_features (list, optional): A list of unstable Rust language features
            that are allowed to be used in the crate.
        extra_named_deps (depset[AliasableDepInfo], optional): Extra named dependencies, passed
            to the compiler via --extern instead of -L. This function takes care not to flatten
            this depset at analysis time.
        stripped_binary (File, optional): Predeclared `.stripped` output file for `rust_binary`. Defaults to None.
        dwp_file (File, optional): Predeclared `.dwp` output file for `rust_binary`. Defaults to None.

    Returns:
        list: A list of the following providers:
            - (CrateInfo): info for the crate we just built; same as `crate_info` parameter.
            - (DepInfo): The transitive dependencies of this crate.
            - (DefaultInfo): The output file for this crate, and its runfiles.
    """
    file = file or ctx.file
    files = files or ctx.files
    extra_env = env or {}
    crate_info_dict = dict(crate_info_dict)

    deps = crate_info_dict.pop("deps")
    proc_macro_deps = crate_info_dict.pop("proc_macro_deps")
    srcs = crate_info_dict.pop("srcs")

    # Keep the transformed list for the search path check. Custom callers
    # supplying a depset already use the deferred input check below.
    direct_compile_data = crate_info_dict.get("compile_data")
    if type(direct_compile_data) == "list":
        crate_info_dict["compile_data"] = depset(direct_compile_data)
    else:
        direct_compile_data = []

    normalized_sources = None
    normalizer = getattr(attr, "source_normalizer", None)
    if normalizer:
        normalized_sources = _normalize_sources(
            ctx,
            normalizer,
            depset(srcs + [crate_info_dict["root"]]),
            crate_info_dict["compile_data"],
        )

    crate_info = rust_common.create_crate_info(
        deps = depset(deps),
        proc_macro_deps = depset(proc_macro_deps),
        srcs = depset([normalized_sources] if normalized_sources else srcs),
        extra_named_deps = extra_named_deps or depset([]),
        **crate_info_dict
    )

    build_metadata = crate_info.metadata
    rustc_output = crate_info.rustc_output
    rustc_rmeta_output = crate_info.rustc_rmeta_output

    # Determine whether to use cc_common.link:
    #  * either if experimental_use_cc_common_link is 1,
    #  * or if experimental_use_cc_common_link is -1 and
    #    the toolchain experimental_use_cc_common_link is true.
    experimental_use_cc_common_link = False
    if hasattr(attr, "experimental_use_cc_common_link"):
        if attr.experimental_use_cc_common_link == 0:
            experimental_use_cc_common_link = False
        elif attr.experimental_use_cc_common_link == 1:
            experimental_use_cc_common_link = True
        elif attr.experimental_use_cc_common_link == -1:
            experimental_use_cc_common_link = rust_toolchain._experimental_use_cc_common_link

    # Bazel cannot remap a filename already embedded in compiled Rust code.
    embeds_paths = "no-rust-path-mapping" in getattr(attr, "tags", [])
    dep_info, build_info, linkstamps = collect_deps(
        deps = deps,
        proc_macro_deps = proc_macro_deps,
        aliases = crate_info.aliases,
        requires_configured_runtime = embeds_paths,
        extra_named_deps = extra_named_deps,
        collect_linkstamps = crate_info.type in ("bin", "cdylib", "proc-macro") and not experimental_use_cc_common_link,
    )
    extra_unsupported_features = [RUST_LINK_CC_FEATURE]
    is_linking_action = crate_info.type not in ("lib", "rlib")
    linker_inputs = dep_info.transitive_noncrates.to_list() if is_linking_action else []
    if crate_info.type in ("bin", "cdylib") and linker_inputs:
        # One or more of the transitive deps is a cc_library / cc_import
        extra_unsupported_features = []
    llvm_codegen = _supports_llvm_codegen(ctx, rust_toolchain, crate_info)
    supports_fdo = llvm_codegen and get_fdo_variables_and_inputs != None and not is_exec_configuration(ctx)
    if not supports_fdo:
        extra_unsupported_features.append("fdo_instrument")
    cc_toolchain, feature_configuration = find_cc_toolchain(
        ctx,
        extra_unsupported_features,
    )
    if not cc_toolchain or not _are_linkstamps_supported(feature_configuration = feature_configuration):
        linkstamps = depset([])

    distributed_thin_lto = (
        llvm_codegen and
        feature_configuration != None and
        cc_common.is_enabled(
            feature_configuration = feature_configuration,
            feature_name = "thin_lto",
        )
    )
    if distributed_thin_lto and not rust_toolchain._experimental_use_allocator_libraries_with_mangled_symbols_setting:
        fail(
            (
                "{}: distributed ThinLTO requires " +
                "--@rules_rust//rust/settings:experimental_use_allocator_libraries_with_mangled_symbols"
            ).format(ctx.label),
        )
    use_cc_common_link = experimental_use_cc_common_link or (
        distributed_thin_lto and crate_info.type == "bin"
    )

    scan_msvc_archive_object = (
        rust_toolchain.target_abi == "msvc" and
        (
            crate_info.type == "staticlib" or
            (
                crate_info.type in ("lib", "rlib") and
                build_info != None and
                build_info.out_dir != None
            )
        )
    )

    # output_o is consumed by cc_common.link, exported for distributed ThinLTO,
    # or scanned instead of an MSVC archive containing native-object paths.
    # crate_info.output.basename keeps output_o distinct for targets that share
    # crate_info.name, including rust_test targets for the same crate.
    output_o = None
    if use_cc_common_link or distributed_thin_lto or scan_msvc_archive_object:
        output_o = ctx.actions.declare_file(crate_info.output.basename + ".o", sibling = crate_info.output)

    runtime_libs = get_cc_toolchain_runtime_libs(cc_toolchain, feature_configuration, crate_info.type, resolve_cc_runtime_linkage(ctx))

    stamp = is_stamping_enabled(attr)

    # Add flags for any 'rustc' lints that are specified.
    lint_files = []
    if hasattr(attr, "lint_config") and attr.lint_config:
        rust_flags = rust_flags + attr.lint_config[LintsInfo].rustc_lint_flags
        lint_files = lint_files + attr.lint_config[LintsInfo].rustc_lint_files

    # Use the same stdlib for --sysroot and -L. Otherwise rustc can select
    # different file names when a remote executor materializes symlinks.
    sysroot = None
    if rust_toolchain._toolchain_generated_sysroot and tool_file == rust_toolchain.rustc:
        sysroot = getattr(rust_toolchain, "rustc_sysroot", None)
    compile_inputs, out_dir, build_env_files, build_flags_files, linkstamp_outs, ambiguous_libs = collect_inputs(
        ctx = ctx,
        sysroot_files = sysroot.files if sysroot else None,
        file = file,
        files = files,
        linkstamps = linkstamps,
        toolchain = rust_toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_info = crate_info,
        dep_info = dep_info,
        build_info = build_info,
        lint_files = lint_files,
        experimental_use_cc_common_link = use_cc_common_link,
        runtime_libs = runtime_libs,
        linker_inputs = linker_inputs,
    )

    # rustc hashes profile flags. The hollow and full rlibs must agree even
    # though the metadata action does not generate machine code.
    if supports_fdo and cc_toolchain:
        fdo_flags, fdo_inputs = _fdo_flags(ctx, cc_toolchain, feature_configuration, crate_info.type, use_cc_common_link)
        rust_flags = rust_flags + fdo_flags
        if fdo_inputs:
            compile_inputs = depset(fdo_inputs, transitive = [compile_inputs])
    compile_inputs_metadata = compile_inputs

    # Metadata is emitted by a separate -Zno-codegen action. The full action
    # emits the linked crate unless cc_common.link does, and emits output_o
    # when output_o is declared.
    emit = []
    if not use_cc_common_link:
        emit.append("link")
    if output_o:
        emit.append(("obj", output_o))

    # Declares the outputs of the rustc compile action.
    # By default this is crate_info.output. If cc_common.link is used, this is
    # output_o because cc_common.link produces crate_info.output.
    outputs = [output_o] if use_cc_common_link else [crate_info.output]

    # Determine whether to pass `--require-explicit-unstable-features true` to the process wrapper:
    require_explicit_unstable_features = False
    if hasattr(attr, "require_explicit_unstable_features"):
        if attr.require_explicit_unstable_features == 0:
            require_explicit_unstable_features = False
        elif attr.require_explicit_unstable_features == 1:
            require_explicit_unstable_features = True
        elif attr.require_explicit_unstable_features == -1:
            require_explicit_unstable_features = rust_toolchain.require_explicit_unstable_features

    # Without a C++ toolchain, check --fission independently of C++ features.
    if not cc_toolchain and not rust_toolchain._skip_fission_for_rust and cc_helper.should_create_per_object_debug_info(
        struct(is_enabled = lambda name: name == "per_object_debug_info"),
        ctx.fragments.cpp,
    ):
        fail(
            "Split debug info (fission) was requested, which requires a configured `cc_toolchain`, " +
            "but no `cc_toolchain` was found for target {}. ".format(ctx.label) +
            "To skip fission for Rust objects and suppress this error, set `--@rules_rust//rust/settings:skip_fission_for_rust`.",
        )

    use_split_debuginfo = False
    if _should_create_per_object_debug_info(feature_configuration, ctx.fragments.cpp):
        if rust_toolchain._skip_fission_for_rust:
            use_split_debuginfo = False
        elif rust_toolchain.channel == "nightly":
            use_split_debuginfo = True
        else:
            fail(
                "Split debug info (fission) was requested, but `-Zsplit-dwarf-out-dir` requires a nightly Rust toolchain " +
                "(current toolchain channel is \"{}\"). ".format(rust_toolchain.channel) +
                "To skip fission for Rust objects and suppress this error, set `--@rules_rust//rust/settings:skip_fission_for_rust`.",
            )
    if use_split_debuginfo:
        rust_flags = rust_flags + [
            "--codegen=split-debuginfo=unpacked",
            "--codegen=debuginfo=full",
        ]
        fission_directory = crate_info.name + "_fission"
        if output_hash:
            fission_directory = fission_directory + "-" + output_hash
        dwo_outputs = ctx.actions.declare_directory(fission_directory, sibling = crate_info.output)
        rust_flags.append(("-Zsplit-dwarf-out-dir=%s", dwo_outputs))

    if hasattr(attr, "link_std_dylib"):
        link_std_dylib = rust_toolchain._link_std_dylib or attr.link_std_dylib
    else:
        link_std_dylib = rust_toolchain._link_std_dylib

    # Build the env snapshot used to detect a user-managed RUSTC_BOOTSTRAP before
    # any rules_rust-injected values are added. Matches the merge order in the
    # main env assembly below.
    env_before_inject = dict(ctx.configuration.default_shell_env)
    env_before_inject.update(crate_info.rustc_env)
    if hasattr(attr, "_extra_rustc_env") and not is_exec_configuration(ctx):
        env_before_inject.update(
            attr._extra_rustc_env[ExtraRustcEnvInfo].extra_rustc_env,
        )

    collected_extra_flags = collect_extra_rustc_flags(
        ctx,
        rust_toolchain,
        crate_info.root,
        crate_info.type,
    )

    user_manages_bootstrap = _user_manages_bootstrap(
        ctx,
        attr,
        env_before_inject,
        collected_extra_flags,
    )
    inject_allow_features_guardrail = (
        not user_manages_bootstrap and
        rust_toolchain.channel != "nightly"
    )

    common_args = dict(
        ctx = ctx,
        attr = attr,
        file = file,
        toolchain = rust_toolchain,
        tool_file = tool_file,
        sysroot_anchor = sysroot.anchor if sysroot else None,
        rust_std = sysroot.rust_std if sysroot else None,
        cc_toolchain = cc_toolchain,
        normalized_sources = normalized_sources,
        feature_configuration = feature_configuration,
        crate_info = crate_info,
        dep_info = dep_info,
        linkstamp_outs = linkstamp_outs,
        ambiguous_libs = ambiguous_libs,
        output_hash = output_hash,
        out_dir = out_dir,
        build_env_files = build_env_files,
        build_flags_files = build_flags_files,
        build_info = build_info,
        force_all_deps_direct = force_all_deps_direct,
        use_json_output = bool(build_metadata) or bool(rustc_output) or bool(rustc_rmeta_output),
        skip_expanding_rustc_env = skip_expanding_rustc_env,
        require_explicit_unstable_features = require_explicit_unstable_features,
        inject_allow_features_guardrail = inject_allow_features_guardrail,
        allowed_unstable_rust_features = allowed_unstable_rust_features,
        link_std_dylib = link_std_dylib,
        runtime_libs = runtime_libs,
        linker_plugin_lto = distributed_thin_lto,
    )

    # Only the full compile declares the profile directory.
    profiling_dir, profiling_flags = setup_zself_profile(ctx, crate_info)
    args, env_from_args = construct_arguments(
        emit = emit,
        rust_flags = rust_flags + profiling_flags,
        bin_link_flags = getattr(build_info, "bin_link_flags", None) if build_info and crate_info.type == "bin" and not crate_info.is_test else None,
        # _spawnvp in bootstrap_process_wrapper does not preserve embedded
        # quotes in direct Windows arguments. rustc reads them from a response file.
        always_use_param_file = rust_toolchain._bootstrapping,
        **common_args
    )

    args_metadata = None
    if build_metadata:
        args_metadata, _ = construct_arguments(
            emit = ["link"],
            rust_flags = rust_flags,
            build_metadata = True,
            **common_args
        )

    env = dict(ctx.configuration.default_shell_env)

    # this is the final list of env vars
    env.update(env_from_args)

    if build_metadata and inject_allow_features_guardrail:
        # RUSTC_BOOTSTRAP=1 is required for -Zno-codegen on stable/beta rustc, and
        # must be set on both the metadata and full actions for SVH compatibility
        # (since RUSTC_BOOTSTRAP affects the crate hash). Skipped on nightly
        # toolchains (where -Zno-codegen works without bootstrap) and when the
        # user manages RUSTC_BOOTSTRAP or -Zallow-features themselves (escape
        # hatch).
        extra_env = {"RUSTC_BOOTSTRAP": "1"} | extra_env
    env.update(extra_env)
    link_env_sources = {key: source for key, source in args.link_env_sources.items() if key not in extra_env}

    if stamp:
        declared_env = ctx.actions.declare_file(crate_info.output.basename + ".declared-env.json", sibling = crate_info.output)
        resolved_env = ctx.actions.declare_file(crate_info.output.basename + ".stamped-env.json", sibling = crate_info.output)

        # Copying the environment into argv can exceed the Windows command-line
        # limit. Use the declared values so executor-local overrides stay local.
        ctx.actions.write(
            output = declared_env,
            content = json.encode([[key, env[key]] for key in sorted(env.keys())]),
        )
        stamp_args = ctx.actions.args()
        stamp_args.add("--resolve-stamp-env")
        stamp_args.add("--output", resolved_env)
        volatile_template = ctx.actions.declare_file(crate_info.output.basename + ".volatile.template", sibling = crate_info.output)
        stamp_args.add("--volatile-template", volatile_template)
        stamp_args.add("--stable-status-file", ctx.info_file)
        stamp_args.add("--declared-env-file", declared_env)
        stamp_args.add_all(build_env_files, before_each = "--env-file")
        if out_dir != None:
            stamp_args.add("--ignore-env-key", "OUT_DIR")
        ctx.actions.run(
            executable = rust_toolchain.process_wrapper,
            inputs = build_env_files + [declared_env, ctx.info_file],
            outputs = [resolved_env, volatile_template],
            arguments = [stamp_args],
            mnemonic = "RustStampEnv",
            progress_message = "Resolving Rust stamp environment %{label}",
            toolchain = toolchain,
            execution_requirements = {"supports-path-mapping": ""},
        )

        # Bazel refreshes this transformation on every build while preserving
        # volatile local invalidation. Remote keys see just the selected values.
        # The API expects a package-relative path. Keep any subdirectory
        # from binary_name, since two binaries may share a basename.
        workspace = ctx.label.workspace_root
        package = paths.join(ctx.bin_dir.path, "" if workspace.startswith("../") else workspace, ctx.label.package)
        volatile_status = ctx.actions.transform_version_file(
            transform_func = _volatile_substitutions,
            template = volatile_template,
            output_file_name = paths.relativize(crate_info.output.path, package) + ".volatile-status.txt",
        )
        stamp_inputs = [resolved_env, volatile_status]
        args.process_wrapper_flags.add("--resolved-env-file", resolved_env)
        args.process_wrapper_flags.add("--volatile-status-file", volatile_status)
        compile_inputs = depset(stamp_inputs, transitive = [compile_inputs])
        if args_metadata:
            args_metadata.process_wrapper_flags.add("--resolved-env-file", resolved_env)
            args_metadata.process_wrapper_flags.add("--volatile-status-file", volatile_status)
            compile_inputs_metadata = depset(stamp_inputs, transitive = [compile_inputs_metadata])

    # For a cdylib that might be added as a dependency to a cc_* target on Windows, it is important to include the
    # interface library that rustc generates in the output files.
    interface_library = None
    if rust_toolchain.target_os == "windows" and crate_info.type == "cdylib":
        # Rustc generates the import library with a `.dll.lib` extension rather than the usual `.lib` one that msvc
        # expects (see https://github.com/rust-lang/rust/pull/29520 for more context).
        interface_library = ctx.actions.declare_file(crate_info.output.basename + ".lib", sibling = crate_info.output)
        outputs.append(interface_library)

    # The action might generate extra output that we don't want to include in the `DefaultInfo` files.
    action_outputs = list(outputs)
    if output_o and output_o not in action_outputs:
        action_outputs.append(output_o)
    if rustc_output:
        action_outputs.append(rustc_output)
    if profiling_dir:
        action_outputs.append(profiling_dir)

    # Get the compilation mode for the current target.
    compilation_mode = get_compilation_mode_opts(ctx, rust_toolchain)

    # Rustc generates a pdb file (on Windows) or a dsym folder (on Apple platforms) so provide it in an output group
    # for crate types that benefit from having debug information in a separate file.
    pdb_file = None
    dsym_folder = None
    if (
        crate_info.type in ("cdylib", "bin") and
        rust_toolchain.target_os in ("darwin", "ios", "macos") and
        (
            not use_cc_common_link or
            cc_common.is_enabled(feature_configuration = feature_configuration, feature_name = "generate_dsym_file")
        )
    ):
        dsym_folder = ctx.actions.declare_directory(crate_info.output.basename + ".dSYM", sibling = crate_info.output)

    if crate_info.type in ("cdylib", "bin") and not use_cc_common_link:
        if rust_toolchain.target_abi == "msvc" and compilation_mode.strip_level == "none":
            pdb_file = ctx.actions.declare_file(crate_info.output.basename[:-len(crate_info.output.extension)] + "pdb", sibling = crate_info.output)
            action_outputs.append(pdb_file)
        elif dsym_folder:
            action_outputs.append(dsym_folder)

    if use_split_debuginfo:
        action_outputs.append(dwo_outputs)  # buildifier: disable=uninitialized

    process_wrapper = rust_toolchain.process_wrapper
    if not process_wrapper:
        fail("No process wrapper was defined for {}".format(ctx.label))

    # With cc_common.link, rustc emits an object File. The separate
    # CppLink action consumes the native link inputs in its own layout.
    # Stripping can merge native search directories even when all input
    # paths are distinct. See docs/src/rust.md for the archive workaround.
    if allow_path_mapping and is_linking_action and not use_cc_common_link:
        # Apple linkers default LC_ID_DYLIB to the output path. A linked
        # consumer would look for bazel-out/cfg/... outside the sandbox.
        apple_cdylib = crate_info.type == "cdylib" and (
            rust_toolchain.target_os == "darwin" or rust_toolchain.target_os in _APPLE_DEPLOYMENT_TARGET_ENV
        )
        allow_path_mapping = (
            not apple_cdylib and
            _link_inputs_support_mapping(ctx, linker_inputs)
        )

    locations = None
    if (allow_path_mapping and
        not embeds_paths and
        not dep_info.proc_macros_require_configured_paths and
        args.flags_support_path_mapping and
        not has_generated_rustc_flags(collected_extra_flags, rust_toolchain) and
        not skip_expanding_rustc_env and
        not lint_files and
        all([can_defer_env(key, env[key], stamp) for key in link_env_sources])):
        locations = _rustc_env_locations(ctx, attr, crate_info, env, stamp, args.data_paths)

    # The bootstrap launcher builds process_wrapper itself. It cannot read
    # --env-file, so keep configured paths when a value needs that transport.
    if rust_toolchain._bootstrapping and (locations or link_env_sources):
        locations = None
    execution_requirements = {"supports-path-mapping": ""} if locations != None else {}

    if not rust_toolchain._bootstrapping:
        # Search code-generating rustc outputs for the resolved action working
        # directory. RustcMetadata has separate arguments and no object code.
        checked_outputs = [output_o] if scan_msvc_archive_object else [outputs[0]]
        if output_o and output_o != checked_outputs[0]:
            checked_outputs.append(output_o)
        args.process_wrapper_flags.add_all(
            checked_outputs,
            before_each = "--check-output-for-working-dir",
            expand_directories = False,
        )

        # The stamp resolver and public CrateInfo keep their configured
        # strings. Only the compiler reads values in its own layout.
        env_args = []
        if locations != None and (locations or link_env_sources):
            values = ctx.actions.args()
            values.set_param_file_format("multiline")
            values.use_param_file("%s", use_always = True)
            if link_env_sources:
                values.add_all([link_env_sources.items()], map_each = _link_env_assignments)
                for key in link_env_sources:
                    env.pop(key)
            for key, tokens in locations.items():
                values.add_joined([key + "="] + tokens, join_with = "", expand_directories = False)
                env.pop(key)
            env_args = ["--env-file", values]

        action_inputs = depset(transitive = [compile_inputs, args.dsymutil_files])
        bind_cargo_paths(args, action_inputs, action_outputs, [process_wrapper.executable], direct_compile_data)
        ctx.actions.run(
            executable = process_wrapper,
            inputs = action_inputs,
            outputs = action_outputs,
            env = env,
            arguments = env_args + args.all,
            mnemonic = mnemonic,
            progress_message = progress_message or "Compiling Rust {} %{{label}} ({})".format(crate_info.type, mnemonic),
            toolchain = toolchain,
            resource_set = get_rustc_resource_set(rust_toolchain),
            execution_requirements = execution_requirements,
        )
        if args_metadata:
            metadata_outputs = [build_metadata] + [x for x in [rustc_rmeta_output] if x]
            bind_cargo_paths(args_metadata, compile_inputs_metadata, metadata_outputs, [process_wrapper.executable], direct_compile_data)
            ctx.actions.run(
                executable = process_wrapper,
                inputs = compile_inputs_metadata,
                outputs = metadata_outputs,
                env = env,
                arguments = env_args + args_metadata.all,
                mnemonic = metadata_mnemonic,
                progress_message = metadata_progress_message or "Compiling Rust metadata {} %{{label}} ({})".format(crate_info.type, metadata_mnemonic),
                toolchain = toolchain,
                execution_requirements = execution_requirements,
            )
    else:
        # Run without process_wrapper
        if build_env_files or build_flags_files or stamp or build_metadata:
            fail("build_env_files, build_flags_files, stamp, build_metadata are not supported when building without process_wrapper")
        ctx.actions.run(
            executable = process_wrapper,
            inputs = compile_inputs,
            outputs = action_outputs,
            env = env,
            arguments = [args.rustc_path, args.rustc_flags],
            mnemonic = mnemonic,
            progress_message = progress_message or "Compiling Rust (without process_wrapper) {} %{{label}} ({})".format(crate_info.type, mnemonic),
            toolchain = toolchain,
            resource_set = get_rustc_resource_set(rust_toolchain),
            execution_requirements = execution_requirements,
        )

    cco_args = {}
    if use_cc_common_link:
        # Wrap the main `.o` file into a compilation output suitable for
        # cc_common.link. The main `.o` file is useful in both PIC and non-PIC
        # modes.
        cco_args["objects"] = depset([output_o])
        cco_args["pic_objects"] = depset([output_o])
        if distributed_thin_lto:
            cco_args["lto_compilation_context"] = cc_common.create_lto_compilation_context(
                objects = {
                    output_o: (None, []),
                },
            )
    if use_split_debuginfo:
        cco_args["dwo_objects"] = depset([dwo_outputs])  # buildifier: disable=uninitialized
        cco_args["pic_dwo_objects"] = depset([dwo_outputs])  # buildifier: disable=uninitialized
    compilation_outputs = cc_common.create_compilation_outputs(**cco_args)
    debug_context = cc_helper.merge_cc_debug_contexts(compilation_outputs, [])
    linking_outputs = None
    dependency_cc_infos = None
    if use_cc_common_link:
        dependency_cc_infos = _collect_link_cc_infos(ctx, attr, rust_toolchain, crate_info, link_std_dylib)
        linking_contexts = [cc_info.linking_context for cc_info in dependency_cc_infos]

        # In the cc_common.link action we need to pass the name of the final
        # binary (output) relative to the package of this target.
        # We compute it by stripping the path to the package directory,
        # which is a prefix of the path of `crate_info.output`.

        # The path to the package dir, including a trailing "/".
        package_dir = ctx.bin_dir.path + "/"

        # For external repositories, workspace root is not part of the output
        # path when sibling repository layout is used (the repository name is
        # part of the bin_dir). This scenario happens when the workspace root
        # starts with "../"
        if ctx.label.workspace_root and not ctx.label.workspace_root.startswith("../"):
            package_dir = package_dir + ctx.label.workspace_root + "/"
        if ctx.label.package:
            package_dir = package_dir + ctx.label.package + "/"

        if not crate_info.output.path.startswith(package_dir):
            fail("The package dir path", package_dir, "should be a prefix of the crate_info.output.path", crate_info.output.path)

        output_relative_to_package = crate_info.output.path[len(package_dir):]

        # Compile actions that produce shared libraries create output of the form "libfoo.so" for linux and macos;
        # cc_common.link expects us to pass "foo" to the name parameter. We cannot simply use crate_info.name because
        # the name of the crate does not always match the name of output file, e.g a crate named foo-bar will produce
        # a (lib)foo_bar output file.
        if crate_info.type == "cdylib":
            output_lib = crate_info.output.basename
            if rust_toolchain.target_os != "windows":
                # Strip the leading "lib" prefix
                output_lib = output_lib[3:]

            # Strip the file extension
            output_lib = output_lib[:-(1 + len(crate_info.output.extension))]

            # Remove the basename (which contains the undesired 'lib' prefix and the file extension)
            output_relative_to_package = output_relative_to_package[:-len(crate_info.output.basename)]

            # Append the name of the library
            output_relative_to_package = output_relative_to_package + output_lib

        additional_linker_outputs = []
        if crate_info.type in ("cdylib", "bin") and cc_common.is_enabled(feature_configuration = feature_configuration, feature_name = "generate_pdb_file"):
            pdb_file = ctx.actions.declare_file(crate_info.output.basename[:-len(crate_info.output.extension)] + "pdb", sibling = crate_info.output)
            additional_linker_outputs.append(pdb_file)

        variables_extension = {}
        if dsym_folder:
            additional_linker_outputs.append(dsym_folder)
            variables_extension["dsym_path"] = dsym_folder

        linking_outputs = cc_common.link(
            actions = ctx.actions,
            feature_configuration = feature_configuration,
            cc_toolchain = cc_toolchain,
            linking_contexts = linking_contexts,
            compilation_outputs = compilation_outputs,
            name = output_relative_to_package,
            stamp = attr.stamp,
            main_output = crate_info.output,
            output_type = "executable" if crate_info.type == "bin" else "dynamic_library",
            additional_outputs = additional_linker_outputs,
            variables_extension = variables_extension,
            # Lets thin_lto_linkstatic_tests_use_shared_nonlto_backends apply, as it does for cc_test.
            test_only_target = cc_helper.is_test_target(ctx) or crate_info.is_test,
        )

        if not dwp_file and rust_toolchain.target_os == "linux" and _should_create_per_object_debug_info(feature_configuration, ctx.fragments.cpp):
            dwp_file = ctx.actions.declare_file(
                crate_info.output.basename + ".dwp",
                sibling = crate_info.output,
            )
            create_debug_packager_actions(
                ctx,
                cc_toolchain,
                dwp_file,
                cc_compilation_outputs = compilation_outputs,
                cc_debug_context = cc_helper.merge_cc_debug_contexts(compilation_outputs, dependency_cc_infos),
                feature_configuration = feature_configuration,
                linking_mode = linker_mode.LINKING_STATIC,
                use_pic = should_use_pic(
                    cc_toolchain = cc_toolchain,
                    feature_configuration = feature_configuration,
                    crate_type = crate_info.type,
                    compilation_mode = ctx.var["COMPILATION_MODE"],
                    toolchain = rust_toolchain,
                ),
                lto_artifacts = linking_outputs.all_lto_artifacts(),
            )

        outputs = [crate_info.output]

    coverage_runfiles = []
    if rust_toolchain.coverage_supported and ctx.configuration.coverage_enabled and crate_info.is_test:
        coverage_runfiles = [rust_toolchain.llvm_cov, rust_toolchain.llvm_profdata] + rust_toolchain.llvm_lib
        collect_cc_coverage = getattr(ctx.executable, "_collect_cc_coverage", None)
        if not collect_cc_coverage:
            collect_cc_coverage = getattr(file, "_collect_cc_coverage", None)

        if collect_cc_coverage:
            coverage_runfiles.append(collect_cc_coverage)

    experimental_use_coverage_metadata_files = rust_toolchain._experimental_use_coverage_metadata_files

    runfiles = ctx.runfiles(
        files = getattr(files, "data", []) +
                ([] if experimental_use_coverage_metadata_files else coverage_runfiles) +
                # Include any generated Rust ABI dylibs as required runfiles.
                ([crate_info.output] if crate_info.type == "dylib" else []) +
                # Include the stdlib dylib when dynamically linking the standard library.
                ([rust_toolchain.rust_std_dylib] if link_std_dylib and rust_toolchain.rust_std_dylib else []),
    )
    transitive_runfiles = []
    crate_attr = getattr(attr, "crate", None)
    for runfiles_attr in (
        getattr(attr, "srcs", []),
        getattr(attr, "deps", []),
        getattr(attr, "link_deps", []),
        getattr(attr, "data", []),
        [crate_attr] if crate_attr else [],
    ):
        if not runfiles_attr:
            continue
        for target in runfiles_attr:
            transitive_runfiles.append(target[DefaultInfo].default_runfiles)
    dep_dylib_files = []

    # A test executable loads the same cc dynamic libraries as a bin, but it
    # reports the type of the crate under test (e.g. "lib"), so it has to be
    # matched on is_test rather than on type. Without this a rust_test's
    # runfiles omit every dylib it needs, and the binary only runs where the
    # execroot _solib_* directory happens to sit next to it -- true for local
    # execution, false for remote execution, where the input tree is exactly the
    # declared runfiles.
    # Deps reached through `crate` (rust_test(crate = ...)) carry the CcInfo for
    # such libraries, so that attribute is scanned alongside `deps`.
    if crate_info.is_test or crate_info.type in ["bin", "cdylib", "dylib", "staticlib"]:
        cc_providing_deps = getattr(attr, "deps", []) + getattr(attr, "link_deps", []) + ([crate_attr] if crate_attr else [])
        dep_dylib_files = [
            library_to_link.dynamic_library
            for dep in cc_providing_deps
            if CcInfo in dep
            for linker_input in dep[CcInfo].linking_context.linker_inputs.to_list()
            for library_to_link in linker_input.libraries
            if _is_dylib(library_to_link) and library_to_link.dynamic_library
        ]
        transitive_runfiles.append(ctx.runfiles(files = dep_dylib_files))

    # On Windows there is no RPATH equivalent. Create symlinks of dylib files
    # next to the binary so the Windows loader can find them. Bazel deduplicates
    # identical symlink actions when multiple binaries in a package share a dylib dep.
    if rust_toolchain.target_os == "windows" and (crate_info.type == "bin" or crate_info.is_test):
        win_dylibs = list(dep_dylib_files)
        if link_std_dylib:
            if rust_toolchain.rust_std_dylib:
                win_dylibs.append(rust_toolchain.rust_std_dylib)
        for dylib in win_dylibs:
            if dylib.dirname != crate_info.output.dirname:
                symlink = ctx.actions.declare_file(dylib.basename, sibling = crate_info.output)
                ctx.actions.symlink(output = symlink, target_file = dylib)
                outputs.append(symlink)

    if cc_toolchain and crate_info.type in ["dylib", "cdylib"]:
        transitive_runfiles.append(ctx.runfiles(
            transitive_files = runtime_libs,
        ))
    runfiles = runfiles.merge_all(transitive_runfiles)

    executable = crate_info.output if crate_info.type == "bin" or crate_info.is_test else None

    instrumented_files_kwargs = {
        "dependency_attributes": ["deps", "crate"],
        "extensions": ["rs"],
        "source_attributes": ["srcs"],
    }

    if experimental_use_coverage_metadata_files:
        instrumented_files_kwargs.update({
            "metadata_files": coverage_runfiles + [executable] if executable else [],
        })

    providers = [
        DefaultInfo(
            # nb. This field is required for cc_library to depend on our output.
            files = depset(outputs),
            runfiles = runfiles,
            executable = executable,
        ),
    ]

    # When invoked by aspects (and when running `bazel coverage`), the
    # baseline_coverage.dat created here will conflict with the baseline_coverage.dat of the
    # underlying target, which is a build failure. So we add an option to disable it so that this
    # function can be invoked from aspects for rules that have its own InstrumentedFilesInfo.
    if include_coverage:
        providers.append(
            coverage_common.instrumented_files_info(
                ctx,
                **instrumented_files_kwargs
            ),
        )

    if crate_info_dict != None:
        # rustc loads the macro in each consuming action. Collect its runtime
        # libraries once here so consumers can share the macro's data depset.
        if crate_info.type == "proc-macro":
            runtimes = []
            requires_configured_runtime = False
            for linker_input in linker_inputs:
                for lib in linker_input.libraries:
                    if not _is_dylib(lib):
                        continue
                    if lib.dynamic_library:
                        runtimes.append(lib.dynamic_library)
                    if _dylib_requires_configured_paths(lib, ctx.bin_dir, for_runtime = True):
                        requires_configured_runtime = True
            crate_info_dict["data"] = depset(runtimes, transitive = [crate_info.data])

            # The loader reads paths embedded by the macro's linker. Its
            # consumers must stage the libraries at those same paths.
            if requires_configured_runtime:
                dep_info_dict = structs.to_dict(dep_info)
                dep_info_dict["requires_configured_runtime"] = True
                dep_info = rust_common.dep_info(**dep_info_dict)

        # Persist only rustc-specific env; the merged `env` above also carries
        # ctx.configuration.default_shell_env, which must not leak through
        # CrateInfo -- it would otherwise clobber cc_toolchain link_env in
        # downstream rust_test(crate = ...) (see bazelbuild/rules_rust#3989).
        crate_info_dict.update({
            "rustc_env": env_from_args,
        })
        crate_info = rust_common.create_crate_info(
            deps = depset(deps),
            proc_macro_deps = depset(proc_macro_deps),
            srcs = depset(srcs),
            extra_named_deps = extra_named_deps or depset([]),
            **crate_info_dict
        )

    if crate_info.type in ["staticlib", "cdylib"]:
        # These rules are not supposed to be depended on by other rust targets, and
        # as such they shouldn't provide a CrateInfo. However, one may still want to
        # write a rust_test for them, so we provide the CrateInfo wrapped in a provider
        # that rust_test understands.
        providers.extend([rust_common.test_crate_info(crate = crate_info), dep_info])
    else:
        providers.extend([crate_info, dep_info])

    use_pic = should_use_pic(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_type = crate_info.type,
        compilation_mode = ctx.var["COMPILATION_MODE"],
        toolchain = rust_toolchain,
    )
    providers += establish_cc_info(
        ctx,
        attr,
        crate_info,
        rust_toolchain,
        cc_toolchain,
        feature_configuration,
        interface_library,
        use_pic,
        debug_context = debug_context,
        lto_object = output_o if distributed_thin_lto else None,
    )

    providers += _establish_debug_package_info(
        ctx = ctx,
        crate_info = crate_info,
        toolchain = rust_toolchain,
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        compilation_outputs = compilation_outputs,
        linking_outputs = linking_outputs,
        dep_cc_infos = dependency_cc_infos,
        link_std_dylib = link_std_dylib,
        use_pic = use_pic,
        stripped_file = stripped_binary,
        dwp_file = dwp_file,
    )

    output_group_info = {}

    if pdb_file:
        output_group_info["pdb_file"] = depset([pdb_file])
    if dsym_folder:
        output_group_info["dsym_folder"] = depset([dsym_folder])
    if dwp_file and _should_create_per_object_debug_info(feature_configuration, ctx.fragments.cpp):
        output_group_info["dwp_file"] = depset([dwp_file])
    if build_metadata:
        output_group_info["build_metadata"] = depset([build_metadata])
        if rustc_rmeta_output:
            output_group_info["rustc_rmeta_output"] = depset([rustc_rmeta_output])
    if rustc_output:
        output_group_info["rustc_output"] = depset([rustc_output])
    if profiling_dir:
        output_group_info["self_profile"] = depset([profiling_dir])
    if output_group_info:
        providers.append(OutputGroupInfo(**output_group_info))

    return struct(
        action_outputs = action_outputs,
        compile_inputs = compile_inputs,
        crate_info = crate_info,
        dep_info = dep_info,
        env = env,
        outputs = outputs,
        providers = providers,
    )

def rustc_compile_action(
        *,
        ctx,
        attr,
        toolchain,
        allow_path_mapping = False,
        rust_flags = [],
        output_hash = None,
        force_all_deps_direct = False,
        crate_info_dict = None,
        skip_expanding_rustc_env = False,
        include_coverage = True,
        allowed_unstable_rust_features = None,
        extra_named_deps = None,
        stripped_binary = None,
        dwp_file = None):
    result = rustc_compile(
        ctx = ctx,
        attr = attr,
        rust_toolchain = toolchain,
        tool_file = toolchain.rustc,
        allow_path_mapping = allow_path_mapping,
        rust_flags = rust_flags,
        output_hash = output_hash,
        force_all_deps_direct = force_all_deps_direct,
        crate_info_dict = crate_info_dict,
        skip_expanding_rustc_env = skip_expanding_rustc_env,
        include_coverage = include_coverage,
        allowed_unstable_rust_features = allowed_unstable_rust_features,
        extra_named_deps = extra_named_deps,
        stripped_binary = stripped_binary,
        dwp_file = dwp_file,
    )
    providers = result.providers

    # A bit unfortunate, but sidecar the lints info so rustdoc can access the
    # set of lints from the target it is documenting.
    if hasattr(attr, "lint_config") and attr.lint_config:
        providers.append(attr.lint_config[LintsInfo])

    return providers

def is_no_std(ctx, toolchain, crate_is_test):
    return not (is_exec_configuration(ctx) or crate_is_test or toolchain._no_std == "off")

def _should_use_rustc_allocator_libraries(toolchain):
    use_or_default = toolchain._experimental_use_allocator_libraries_with_mangled_symbols
    if use_or_default not in [-1, 0, 1]:
        fail("unexpected value of experimental_use_allocator_libraries_with_mangled_symbols (should be one of [-1, 0, 1]): " + use_or_default)
    if use_or_default == -1:
        return toolchain._experimental_use_allocator_libraries_with_mangled_symbols_setting
    return bool(use_or_default)

def _collect_link_cc_infos(ctx, attr, toolchain, crate_info, link_std_dylib):
    """Collects CcInfo providers for the standard library, allocator, and dependencies.

    Args:
        ctx (ctx): The calling rule's context object.
        attr (struct): Rust compilation attributes, including malloc.
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        crate_info (CrateInfo): The `CrateInfo` provider of the target crate.
        link_std_dylib (bool): Whether the standard library is dynamically linked.

    Returns:
        list[CcInfo]: `CcInfo` providers for malloc, std/alloc, stdlib linkflags, and crate dependencies.
    """
    malloc_library = attr._custom_malloc or attr.malloc
    cc_infos = [
        cc_info
        for cc_info in [
            malloc_library[CcInfo],
            _get_std_and_alloc_info(ctx, toolchain, crate_info, link_std_dylib),
            toolchain.stdlib_linkflags,
        ]
        if cc_info
    ]
    for dep in crate_info.deps.to_list():
        cc_infos.extend(_collect_dep_cc_infos(dep))
    return cc_infos

def _establish_debug_package_info(
        ctx,
        crate_info,
        toolchain,
        cc_toolchain,
        feature_configuration,
        compilation_outputs,
        linking_outputs,
        dep_cc_infos,
        link_std_dylib,
        use_pic,
        stripped_file,
        dwp_file):
    """Creates `.stripped` and `.dwp` actions for `rust_binary` targets and returns `DebugPackageInfo`.

    Mirrors `cc_binary` behavior in `rules_cc` so `rust_binary` targets expose
    `%{name}.stripped` and `%{name}.dwp` implicit outputs and provide `DebugPackageInfo`.

    Args:
        ctx (ctx): The calling rule's context object.
        crate_info (CrateInfo): The `CrateInfo` provider of the target crate.
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        cc_toolchain (CcToolchainInfo): The current `CcToolchainInfo`.
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        compilation_outputs (CcCompilationOutputs): The current crate's compilation outputs (`dwo` outputs).
        linking_outputs (CcLinkingOutputs): Outputs from `cc_common.link`, if used (for LTO `.dwo` artifacts).
        dep_cc_infos (list[CcInfo], optional): Precomputed dependency `CcInfo` list, if already collected.
        link_std_dylib (bool): Whether the standard library is dynamically linked.
        use_pic (bool): Whether the build uses PIC.
        stripped_file (File, optional): Predeclared `.stripped` output file, or `None` if not applicable.
        dwp_file (File, optional): Predeclared `.dwp` output file, or `None` if not applicable.

    Returns:
        list[DebugPackageInfo]: A single-element list with `DebugPackageInfo` for eligible
            `rust_binary` targets, or an empty list otherwise.
    """
    if not stripped_file or not dwp_file:
        return []

    if not cc_toolchain or not hasattr(cc_toolchain, "_strip_files"):
        ctx.actions.symlink(output = stripped_file, target_file = crate_info.output)
        ctx.actions.write(output = dwp_file, content = "")
        return []

    cc_helper.create_strip_action(
        ctx,
        cc_toolchain,
        ctx.fragments.cpp,
        crate_info.output,
        stripped_file,
        feature_configuration,
    )
    if dep_cc_infos == None:
        dep_cc_infos = _collect_link_cc_infos(ctx, ctx.attr, toolchain, crate_info, link_std_dylib)
    cc_debug_context = cc_helper.merge_cc_debug_contexts(
        compilation_outputs,
        dep_cc_infos,
    )

    # create_debug_packager_actions packages all transitive .dwo files into dwp_file,
    # or writes an empty dwp_file when fission/split-debuginfo is disabled.
    dwo_files = create_debug_packager_actions(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        dwp_output = dwp_file,
        cc_compilation_outputs = compilation_outputs,
        cc_debug_context = cc_debug_context,
        feature_configuration = feature_configuration,
        linking_mode = linker_mode.LINKING_STATIC,
        use_pic = use_pic,
        lto_artifacts = linking_outputs.all_lto_artifacts() if linking_outputs else (),
    )
    should_create_per_object_debug_info = _should_create_per_object_debug_info(
        feature_configuration,
        ctx.fragments.cpp,
    )

    # Bazel 8's native DebugPackageInfo cannot accept dwo_files, even when
    # create_debug_packager_actions in rules_cc returns a depset.
    debug_package_kwargs = {}
    if dwo_files != None and bazel_features.cc.cc_common_is_in_rules_cc:
        debug_package_kwargs["dwo_files"] = dwo_files

    return [
        DebugPackageInfo(
            target_label = ctx.label,
            stripped_file = stripped_file,
            unstripped_file = crate_info.output,
            dwp_file = dwp_file if should_create_per_object_debug_info else None,
            **debug_package_kwargs
        ),
    ]

def _should_create_per_object_debug_info(feature_configuration, cpp_configuration):
    if not feature_configuration:
        return False

    # Bazel 7 exposes is_enabled through cc_common. Keep the --fission
    # check in rules_cc because Bazel restricts the C++ fragment API.
    features = feature_configuration
    if not hasattr(features, "is_enabled"):
        features = struct(is_enabled = lambda name: cc_common.is_enabled(
            feature_configuration = feature_configuration,
            feature_name = name,
        ))
    return cc_helper.should_create_per_object_debug_info(features, cpp_configuration)

def _get_std_and_alloc_info(ctx, toolchain, crate_info, link_std_dylib):
    # Handles standard libraries and allocator shims.
    #
    # The standard libraries vary across two dimensions:
    # * "std" vs "nostd" flavors,
    # * dynamically vs statically linked.
    #
    # The allocator libraries vary along two dimensions:
    # * the type of rust allocator used (default or global)
    # * the mechanism providing the libraries (via the rust rules
    #   allocator_libraries attribute, or via the rust toolchain allocator
    #   attributes).
    #
    # When provided, the allocator_libraries attribute takes precedence over the
    # toolchain allocator attributes.
    if link_std_dylib and not toolchain.libstd_dylib_and_allocator_ccinfo:
        fail("link_std_dylib was requested but no std dylib is available for this toolchain target.")

    libs = None
    attr_allocator_library = None
    attr_global_allocator_library = None
    if _should_use_rustc_allocator_libraries(toolchain) and hasattr(ctx.attr, "allocator_libraries"):
        libs = ctx.attr.allocator_libraries[AllocatorLibrariesInfo]
        attr_allocator_library = libs.allocator_library
        attr_global_allocator_library = libs.global_allocator_library
    uses_libtest_harness = crate_info.is_test and getattr(ctx.attr, "use_libtest_harness", True)
    if not is_exec_configuration(ctx) and toolchain._experimental_use_global_allocator:
        info = libs if attr_global_allocator_library else toolchain
        if is_no_std(ctx, toolchain, crate_info.is_test):
            return info.nostd_and_global_allocator_ccinfo
        if uses_libtest_harness:
            if link_std_dylib:
                return info.libtest_dylib_and_global_allocator_ccinfo
            return info.libtest_and_global_allocator_ccinfo
        if link_std_dylib:
            return info.libstd_dylib_and_global_allocator_ccinfo
        return info.libstd_and_global_allocator_ccinfo

    info = libs if attr_allocator_library else toolchain
    if uses_libtest_harness:
        if link_std_dylib:
            return info.libtest_dylib_and_allocator_ccinfo
        return info.libtest_and_allocator_ccinfo
    if link_std_dylib:
        return info.libstd_dylib_and_allocator_ccinfo
    return info.libstd_and_allocator_ccinfo

def _link_inputs_support_mapping(ctx, linker_inputs):
    output_root = ctx.bin_dir.path.partition("/")[0] + "/"
    for linker_input in linker_inputs:
        # Unlike toolchain feature flags, these strings reach rustc verbatim.
        # A generated path can be embedded in a flag such as -Wl,-order_file,...
        for flag in linker_input.user_link_flags:
            if output_root in flag.replace("\\", "/"):
                return False

        for lib in linker_input.libraries:
            if _is_dylib(lib) and _dylib_requires_configured_paths(lib, ctx.bin_dir):
                return False
    return True

def _dylib_requires_configured_paths(lib, output_root, *, for_runtime = False):
    runtime = lib.dynamic_library or lib.interface_library

    # alwayslink passes the full path to the linker. Without a SONAME,
    # ELF linkers can record that path in DT_NEEDED. Source paths stay
    # valid when the consumer maps its inputs.
    if lib.alwayslink:
        return not for_runtime or (runtime and not runtime.is_source)

    # A relative RPATH can embed a configuration name across output roots.
    return runtime and not runtime.is_source and runtime.root != output_root

def _is_dylib(dep):
    """Determine if the dependency represents a dynamic library.

    Args:
        dep (LibraryToLink): The `LibraryToLink` component of a target (e.g. from `CcInfo`)

    Returns:
        bool: True if the dependency should be thought of as a dynamic library.
    """
    return not bool(dep.static_library or dep.pic_static_library)

def _collect_nonstatic_linker_inputs(cc_info, include_final_link_requirements):
    nonstatic_linker_inputs = []
    for linker_input in cc_info.linking_context.linker_inputs.to_list():
        dylibs = [
            lib
            for lib in linker_input.libraries
            if _is_dylib(lib)
        ]
        user_link_flags = linker_input.user_link_flags if include_final_link_requirements else []
        additional_inputs = linker_input.additional_inputs if include_final_link_requirements else []
        if dylibs or user_link_flags or additional_inputs:
            nonstatic_linker_inputs.append(cc_common.create_linker_input(
                owner = linker_input.owner,
                libraries = depset(dylibs),
                user_link_flags = depset(user_link_flags),
                additional_inputs = depset(additional_inputs),
            ))
    return nonstatic_linker_inputs

def _collect_dep_cc_infos(dep):
    cc_infos = []
    crate_group = getattr(dep, "crate_group_info", None)
    if crate_group:
        for group_dep in crate_group.dep_variant_infos.to_list():
            if group_dep.cc_info:
                cc_infos.append(group_dep.cc_info)
    elif dep.cc_info:
        cc_infos.append(dep.cc_info)

    return cc_infos

def _add_codegen_units_flags(toolchain, emit, args):
    """Adds flags to an Args object to configure codegen_units for 'rustc'.

    https://doc.rust-lang.org/rustc/codegen-options/index.html#codegen-units

    Args:
        toolchain (rust_toolchain): The current target's `rust_toolchain`.
        emit (list): Values for the --emit flag to rustc.
        args (Args): A reference to an Args object
    """

    # If we're emitting an object file, the build rules expect to see a single
    # object file.
    if _will_emit_object_file(emit):
        args.add("-Ccodegen-units=1")
        return

    if not is_codegen_units_enabled(toolchain):
        return

    args.add("-Ccodegen-units={}".format(toolchain._codegen_units))

def establish_cc_info(
        ctx,
        attr,
        crate_info,
        toolchain,
        cc_toolchain,
        feature_configuration,
        interface_library,
        use_pic,
        debug_context = None,
        lto_object = None):
    """If the produced crate is suitable yield a CcInfo to allow for interop with cc rules

    Args:
        ctx (ctx): The rule's context object
        attr (struct): Attributes to use in gathering CcInfo
        crate_info (CrateInfo): The CrateInfo provider of the target crate
        toolchain (rust_toolchain): The current `rust_toolchain`
        cc_toolchain (CcToolchainInfo): The current `CcToolchainInfo`
        feature_configuration (FeatureConfiguration): Feature configuration to be queried.
        interface_library (File): Optional interface library for cdylib crates on Windows.
        use_pic: (boolean): Whether the build should use PIC.
        debug_context (CcDebugContextInfo): The current debug context.
        lto_object (File): Optional full LLVM bitcode object for distributed ThinLTO.

    Returns:
        list: A list containing the `CcInfo` provider and optionally `AllocatorLibrariesImplInfo`
            provider used when this crate is used as the rust allocator library implementation.
    """

    # A test will not need to produce CcInfo as nothing can depend on test targets
    if crate_info.is_test:
        return []

    # Only generate CcInfo for particular crate types
    if crate_info.type not in ("dylib", "staticlib", "cdylib", "rlib", "lib"):
        return []

    library_to_link = None

    if crate_info.type == "staticlib":
        if cc_toolchain:
            kwargs = {}
            if use_pic:
                kwargs["pic_static_library"] = crate_info.output
            else:
                kwargs["static_library"] = crate_info.output

            library_to_link = cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                alwayslink = getattr(attr, "alwayslink", False),
                **kwargs
            )
    elif crate_info.type in ("rlib", "lib"):
        # bazel hard-codes a check for endswith((".a", ".pic.a",
        # ".lib")) in create_library_to_link, so we work around that
        # by creating a symlink to the .rlib with a .a extension.
        dot_a = make_static_lib_symlink(ctx.label.package, ctx.actions, crate_info.output)

        if cc_toolchain:
            kwargs = {}
            if use_pic:
                kwargs["pic_static_library"] = dot_a
            else:
                kwargs["static_library"] = dot_a

            lto_compilation_context = None
            if lto_object:
                lto_compilation_context = cc_common.create_lto_compilation_context(
                    objects = {
                        lto_object: (None, []),
                    },
                )

            library_to_link_kwargs = dict(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                alwayslink = getattr(attr, "alwayslink", False),
                **kwargs
            )
            if lto_object:
                if use_pic:
                    library_to_link_kwargs.update({
                        "pic_objects": [lto_object],
                        "pic_lto_compilation_context": lto_compilation_context,
                    })
                else:
                    library_to_link_kwargs.update({
                        "objects": [lto_object],
                        "lto_compilation_context": lto_compilation_context,
                    })

            library_to_link = cc_common.create_library_to_link(**library_to_link_kwargs)
    elif crate_info.type == "cdylib":
        if cc_toolchain:
            library_to_link = cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                dynamic_library = crate_info.output,
                interface_library = interface_library,
            )
    elif crate_info.type == "dylib":
        if cc_toolchain:
            library_to_link = cc_common.create_library_to_link(
                actions = ctx.actions,
                feature_configuration = feature_configuration,
                cc_toolchain = cc_toolchain,
                dynamic_library = crate_info.output,
            )
    else:
        fail("Unexpected case")

    link_input = cc_common.create_linker_input(
        owner = crate_info.owner or ctx.label,
        libraries = depset([library_to_link]) if library_to_link else depset(),
    )

    linking_context = cc_common.create_linking_context(
        # TODO - What to do for no_std?
        linker_inputs = depset([link_input]),
    )

    cc_infos = [
        CcInfo(
            linking_context = linking_context,
            debug_context = debug_context,
        ),
        toolchain.stdlib_linkflags,
    ]

    # Flattening is okay since crate_info.deps only records direct deps.
    for dep in crate_info.deps.to_list():
        for dep_cc_info in _collect_dep_cc_infos(dep):
            # Static dependencies are bundled into both crate types. Shared libraries
            # remain final-link dependencies, as do a staticlib's user link flags.
            if crate_info.type in ["cdylib", "staticlib"]:
                nonstatic_linker_inputs = _collect_nonstatic_linker_inputs(
                    dep_cc_info,
                    include_final_link_requirements = crate_info.type == "staticlib",
                )
                if nonstatic_linker_inputs:
                    linking_context = cc_common.create_linking_context(
                        linker_inputs = depset(nonstatic_linker_inputs),
                    )
                    cc_infos.append(CcInfo(linking_context = linking_context))
            else:
                cc_infos.append(dep_cc_info)

    if crate_info.type in ("rlib", "lib"):
        # We're an rlib or lib, which uses the default toolchain setting for std dylib linking.
        libstd_and_allocator_cc_info = _get_std_and_alloc_info(ctx, toolchain, crate_info, toolchain._link_std_dylib)
        if libstd_and_allocator_cc_info:
            # TODO: if we already have an rlib in our deps, we could skip this
            cc_infos.append(libstd_and_allocator_cc_info)

    providers = [cc_common.merge_cc_infos(cc_infos = cc_infos)]
    if crate_info.type in ("staticlib", "rlib", "lib"):
        providers.append(AllocatorLibrariesImplInfo(library_to_link = library_to_link))
    return providers

def add_edition_flags(args, crate):
    """Adds the Rust edition flag to an arguments object reference

    Args:
        args (Args): A reference to an Args object
        crate (CrateInfo): A CrateInfo provider
    """
    if crate.edition != "2015":
        args.add(crate.edition, format = "--edition=%s")

def _process_build_scripts(
        build_info,
        dep_info,
        crate_type,
        is_test = False,
        include_link_flags = True,
        include_transitive_data = False):
    """Gathers the outputs from a target's `cargo_build_script` action.

    Args:
        build_info (BuildInfo): The target Build's dependency info.
        dep_info (DepInfo): The Depinfo provider form the target Crate's set of inputs.
        crate_type (str): The consuming crate type.
        is_test (bool): Whether the consumer is a test harness.
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        include_transitive_data (bool, optional): Whether to include transitive data dependencies in compile inputs.

    Returns:
        tuple: A tuple: A tuple of the following items:
            - (depset[File]): A list of all build info `OUT_DIR` File objects
            - (File|None): The `File` for the current build info's `OUT_DIR`,
              or `None` when no build script supplies one. Exposed so that
              consumers can pass it through `Args.add_all`, which lets
              Bazel's path mapping (`--experimental_output_paths=strip`)
              rewrite the path at argv-expansion time.
            - (File): An optional path to a generated environment file from a `cargo_build_script` target
            - (depset[File]): All direct and transitive build flags from the current build info.
    """
    direct_inputs = []
    transitive_inputs = [dep_info.link_search_path_files]
    if include_transitive_data:
        transitive_inputs.append(dep_info.transitive_data)

    # Arguments to the commandline line wrapper that are going to be used
    # to create the final command line
    out_dir = None
    build_env_file = None
    build_flags_files = []

    # We include the direct dep build_info because crates which use cargo build scripts may need to e.g. include_str! a generated file.
    if build_info:
        if build_info.out_dir:
            out_dir = build_info.out_dir
            direct_inputs.append(build_info.out_dir)
        build_env_file = build_info.rustc_env
        if build_info.flags:
            build_flags_files.append(build_info.flags)
        if build_info.linker_flags and include_link_flags:
            build_flags_files.append(build_info.linker_flags)
            direct_inputs.append(build_info.linker_flags)

        # `cargo::rustc-link-arg-bins` applies only to binary targets, and (like
        # cargo) only from the crate's own build script — not transitively.
        if crate_type == "bin" and not is_test and getattr(build_info, "bin_link_flags", None):
            direct_inputs.append(build_info.bin_link_flags)

        transitive_inputs.append(build_info.compile_data)
        transitive_inputs.append(getattr(build_info, "build_script_data", depset()))

    # We include transitive dep build_infos because cargo build scripts may generate files which get linked into the final binary.
    # This should probably only actually be exposed to actions which link.
    for dep_build_info in dep_info.transitive_build_infos.to_list():
        if dep_build_info.out_dir:
            direct_inputs.append(dep_build_info.out_dir)
        transitive_inputs.append(dep_build_info.compile_data)

        # `cargo::rustc-cdylib-link-arg` applies only to cdylib targets, and (like
        # cargo, see rust-lang/cargo#9562) propagates transitively to them. The
        # crate's own build script is included here via `transitive_build_infos`.
        if crate_type == "cdylib" and not is_test and getattr(dep_build_info, "cdylib_link_flags", None):
            build_flags_files.append(dep_build_info.cdylib_link_flags)
            direct_inputs.append(dep_build_info.cdylib_link_flags)

    out_dir_compile_inputs = depset(
        direct_inputs,
        transitive = transitive_inputs,
    )

    return (
        out_dir_compile_inputs,
        out_dir,
        build_env_file,
        depset(build_flags_files, transitive = [dep_info.link_search_path_files]),
    )

def _compute_rpaths(toolchain, output_dir, dep_info, use_pic, link_std_dylib, output_file = None, workspace_name = "", dynamic_runtime_libs = None):
    """Determine the artifact's rpaths relative to the bazel root for runtime linking of shared libraries.

    Args:
        toolchain (rust_toolchain): The current `rust_toolchain`
        output_dir (str): The output directory of the current target
        dep_info (DepInfo): The current target's dependency info
        use_pic: If set, prefers pic_static_library over static_library.
        link_std_dylib (bool): If the current target should link the stdlib as a dynamic library.
        output_file (File): The output binary file, used for runfiles-tree RPATHs.
        workspace_name (str): The workspace name, used for runfiles-tree RPATHs.
        dynamic_runtime_libs (depset[File], optional): Dynamic runtime libraries
            from the C++ toolchain.

    Returns:
        depset: A set of relative paths from the output directory to each dependency
    """

    # Windows has no rpath equivalent, so always return an empty depset.
    # Fuchsia assembles shared libraries during packaging.
    if toolchain.target_os == "windows" or toolchain.target_os == "fuchsia":
        return depset([])

    # RPATHs need the staged runtime library, not a separate link-time interface.
    dylibs = [
        lib.dynamic_library or get_preferred_artifact(lib, use_pic)
        for linker_input in dep_info.transitive_noncrates.to_list()
        for lib in linker_input.libraries
        if _is_dylib(lib)
    ]
    if dynamic_runtime_libs != None:
        dylibs.extend(dynamic_runtime_libs.to_list())

    # Include std dylib if dylib linkage is enabled
    if link_std_dylib:
        # TODO: Make toolchain.rust_std to only include libstd.so
        # When dylib linkage is enabled, toolchain.rust_std should only need to
        # include libstd.so. Hence, no filtering needed.
        if toolchain.rust_std_dylib:
            dylibs.append(toolchain.rust_std_dylib)

    if not dylibs:
        return depset([])

    # For darwin, dylibs compiled by Bazel will fail to be resolved at runtime
    # without a version of Bazel that includes
    # https://github.com/bazelbuild/bazel/pull/13427. This is known to not be
    # included in Bazel 4.1 and below.
    if toolchain.target_os not in ["linux", "darwin", "macos", "android"]:
        fail("Runtime linking is not supported on {}, but found {}".format(
            toolchain.target_os,
            dep_info.transitive_noncrates,
        ))

    # RPATHs must cover three execution scenarios:
    #
    # A) Binary runs from exec root (local, sandboxed, or as symlink).
    # $ORIGIN is the exec-root dir. Exec-root-relative RPATHs resolve.
    #
    # B) Binary runs from exec root but dylibs are only in the runfiles tree.
    #  $ORIGIN is the exec-root dir, and the runfiles tree is at
    # $ORIGIN/<basename>.runfiles/.
    #
    # C) Binary runs from inside the runfiles tree. $ORIGIN is inside
    # <basename>.runfiles/<workspace>/pkg/. Short-path-relative RPATHs
    # navigate within the runfiles tree.

    # (A) Exec-root RPATHs.
    rpaths = [
        relativize(lib_dir, output_dir)
        for lib_dir in _get_dir_names(dylibs)
    ]

    if output_file and workspace_name:
        # (B) Runfiles-from-outside RPATHs.
        runfiles_base = output_file.basename + ".runfiles"
        runfiles_dirs = {}
        for f in dylibs:
            short_dir = paths.dirname(f.short_path)
            if f.short_path.startswith("../"):
                # External repo: short_path is "../<repo>/<path>", runfiles
                # tree places it at "<repo>/<path>" at the runfiles root.
                runfiles_dirs[paths.join(runfiles_base, short_dir[3:])] = None
            else:
                # Main repo: runfiles tree places it under "<workspace>/".
                runfiles_dirs[paths.join(runfiles_base, workspace_name, short_dir)] = None
        rpaths.extend(runfiles_dirs.keys())

        # (C) Short-path RPATHs (binary running inside runfiles tree).
        output_short_dir = paths.dirname(output_file.short_path)
        for f in dylibs:
            rpath = relativize(paths.dirname(f.short_path), output_short_dir)
            if rpath not in rpaths:
                rpaths.append(rpath)

    return depset(rpaths)

def _get_dir_names(files):
    """Returns a list of directory names from the given list of File objects

    Args:
        files (list): A list of File objects

    Returns:
        list: A list of directory names for all files
    """
    dirs = {}
    for f in files:
        dirs[f.dirname] = None
    return dirs.keys()

def add_crate_link_flags(args, dep_info, force_all_deps_direct = False, use_metadata = False):
    """Adds link flags to an Args object reference

    Args:
        args (Args): An arguments object reference
        dep_info (DepInfo): The current target's dependency info
        force_all_deps_direct (bool, optional): Whether to pass the transitive rlibs with --extern
            to the commandline as opposed to -L.
        use_metadata (bool, optional): Build command line arguments using metadata for crates that provide it.
    """

    direct_crates = depset(
        transitive = [
            dep_info.direct_crates,
            dep_info.transitive_crates,
        ],
    ) if force_all_deps_direct else dep_info.direct_crates

    crate_to_link_flags = _crate_to_link_flag_metadata if use_metadata else _crate_to_link_flag
    args.add_all(direct_crates, uniquify = True, map_each = crate_to_link_flags)

    args.add_all(
        dep_info.transitive_crate_outputs,
        map_each = _get_dirname,
        uniquify = True,
        format_each = "-Ldependency=%s",
    )

    # Metadata-consuming actions also need -Ldependency pointing at the `_meta/`
    # subdir for transitive resolution; the full-rlib scan above excludes it by design.
    if use_metadata:
        args.add_all(
            dep_info.transitive_crates,
            map_each = _get_crate_metadata_dirname,
            uniquify = True,
            format_each = "-Ldependency=%s",
        )

def _crate_to_link_flag_metadata(crate):
    """A helper macro used by `add_crate_link_flags` for adding crate link flags to a Arg object

    Args:
        crate (CrateInfo|AliasableDepInfo): A CrateInfo or an AliasableDepInfo provider

    Returns:
        list: Link flags for the given provider
    """

    # This is AliasableDepInfo, we should use the alias as a crate name
    if hasattr(crate, "dep"):
        name = crate.name
        crate_info = crate.dep
    else:
        name = crate.name
        crate_info = crate

    lib_or_meta = crate_info.metadata
    if not crate_info.metadata or not crate_info.metadata_supports_pipelining:
        lib_or_meta = crate_info.output
    return ["--extern={}={}".format(name, lib_or_meta.path)]

def _crate_to_link_flag(crate):
    """A helper macro used by `add_crate_link_flags` for adding crate link flags to a Arg object

    Args:
        crate (CrateInfo|AliasableDepInfo): A CrateInfo or an AliasableDepInfo provider

    Returns:
        list: Link flags for the given provider
    """

    # This is AliasableDepInfo, we should use the alias as a crate name
    if hasattr(crate, "dep"):
        name = crate.name
        crate_info = crate.dep
    else:
        name = crate.name
        crate_info = crate
    return ["--extern={}={}".format(name, crate_info.output.path)]

def _get_crate_dirname(crate):
    """A helper macro used by `add_crate_link_flags` for getting the directory name of the current crate's output path

    Args:
        crate (CrateInfo): A CrateInfo provider from the current rule

    Returns:
        str: The directory name of the the output File that will be produced.
    """
    return crate.output.dirname

def _get_crate_metadata_dirname(crate):
    """The directory containing `crate`'s hollow `_meta.rlib`, if any.

    Pipelined libraries emit their hollow rlib to a `_meta/` subdir of the
    full rlib's directory. Returning that subdir adds an extra `-Ldependency`
    path for transitive resolution in metadata-using actions. Crates without
    pipelined metadata return None so no spurious flag is emitted.
    """
    if crate.metadata and crate.metadata_supports_pipelining:
        return crate.metadata.dirname
    return None

def portable_link_flags(
        lib,
        use_pic,
        ambiguous_libs,
        get_lib_name,
        for_darwin = False,
        flavor_msvc = False):
    """_summary_

    Args:
        lib (_type_): _description_
        use_pic (_type_): _description_
        ambiguous_libs (_type_): _description_
        get_lib_name (_type_): _description_
        for_darwin (bool, optional): _description_. Defaults to False.
        flavor_msvc (bool, optional): _description_. Defaults to False.

    Returns:
        _type_: _description_
    """
    artifact = get_preferred_artifact(lib, use_pic)
    if ambiguous_libs and artifact in ambiguous_libs:
        artifact = ambiguous_libs[artifact]
    if lib.static_library or lib.pic_static_library:
        # To ensure appropriate linker library argument order, in the presence
        # of both native libraries that depend on rlibs and rlibs that depend
        # on native libraries, we use an approach where we "sandwich" the
        # rust libraries between two similar sections of all of native
        # libraries:
        # n1 n2 ... r1 r2 ... n1 n2 ...
        # A         B         C
        # This way any dependency from a native library to a rust library
        # is resolved from A to B, and any dependency from a rust library to
        # a native one is resolved from B to C.
        # The question of resolving dependencies from a native library from A
        # to any rust library is addressed in a different place, where we
        # create symlinks to the rlibs, pretending they are native libraries,
        # and adding references to these symlinks in the native section A.
        # We rely in the behavior of -Clink-arg to put the linker args
        # at the end of the linker invocation constructed by rustc.

        # We skip adding `-Clink-arg=-l` for libstd and libtest from the standard library, as
        # these two libraries are present both as an `.rlib` and a `.so` format.
        # On linux, Rustc adds a -Bdynamic to the linker command line before the libraries specified
        # with `-Clink-arg`, which leads to us linking against the `.so`s but not putting the
        # corresponding value to the runtime library search paths, which results in a
        # "cannot open shared object file: No such file or directory" error at execution time.
        # We can fix this by adding a `-Clink-arg=-Bstatic` on linux, but we don't have that option for
        # macos. The proper solution for this issue would be to remove `libtest-{hash}.so` and `libstd-{hash}.so`
        # from the toolchain. However, it is not enough to change the toolchain's `rust_std_{...}` filegroups
        # here: https://github.com/bazelbuild/rules_rust/blob/a9d5d894ad801002d007b858efd154e503796b9f/rust/private/repository_utils.bzl#L144
        # because rustc manages to escape the sandbox and still finds them at linking time.
        # We need to modify the repository rules to erase those files completely.
        if "lib/rustlib" in artifact.path and (
            artifact.basename.startswith("libtest-") or artifact.basename.startswith("libstd-") or
            artifact.basename.startswith("test-") or artifact.basename.startswith("std-")
        ):
            return [] if for_darwin else ["-lstatic=%s" % get_lib_name(artifact)]

        if flavor_msvc:
            return [
                "-lstatic=%s" % get_lib_name(artifact),
                "-Clink-arg={}".format(artifact.basename),
            ]
        else:
            return [
                "-lstatic=%s" % get_lib_name(artifact),
                "-Clink-arg=-l{}".format(get_lib_name(artifact)),
            ]
    elif _is_dylib(lib):
        return [
            "-ldylib=%s" % get_lib_name(artifact),
        ]

    return []

def _add_user_link_flags(ret, linker_input):
    ret.extend(["--codegen=link-arg={}".format(flag) for flag in linker_input.user_link_flags])

def _link_arg_compatible_link_flags(flags, link_libraries_as_link_args):
    if not link_libraries_as_link_args:
        return flags

    ret = []
    for flag in flags:
        if flag.startswith("-Clink-arg=") or flag.startswith("--codegen=link-arg="):
            ret.append(flag)
        elif flag.startswith("-ldylib="):
            ret.append("-Clink-arg=-l" + flag[len("-ldylib="):])
    return ret

def _make_link_flags_windows(make_link_flags_args, flavor_msvc, use_direct_driver):
    linker_input, use_pic, ambiguous_libs, include_link_flags, link_libraries_as_link_args = make_link_flags_args
    ret = []
    prefix = "" if use_direct_driver else "-Wl,"
    for lib in linker_input.libraries:
        if lib.alwayslink:
            if flavor_msvc:
                ret.append("-Clink-arg=/WHOLEARCHIVE:%s" % get_preferred_artifact(lib, use_pic).path)
            else:
                ret.extend([
                    ("-Clink-arg=%s--whole-archive" % prefix),
                    ("-Clink-arg=%s" % get_preferred_artifact(lib, use_pic).path),
                    ("-Clink-arg=%s--no-whole-archive" % prefix),
                ])
        elif include_link_flags:
            get_lib_name = get_lib_name_for_windows if flavor_msvc else get_lib_name_default
            ret.extend(portable_link_flags(lib, use_pic, ambiguous_libs, get_lib_name, flavor_msvc = flavor_msvc))

    # Windows toolchains can inherit POSIX defaults like -pthread from C deps,
    # which fails to link with the MinGW/LLD toolchain. Drop them here.
    for flag in linker_input.user_link_flags:
        if flag in ("-pthread", "-lpthread"):
            continue
        ret.append("--codegen=link-arg={}".format(flag))
    return _link_arg_compatible_link_flags(ret, link_libraries_as_link_args)

def _make_link_flags_windows_msvc(make_link_flags_args, use_direct_driver):
    return _make_link_flags_windows(make_link_flags_args, flavor_msvc = True, use_direct_driver = use_direct_driver)

def _make_link_flags_windows_gnu(make_link_flags_args, use_direct_driver):
    return _make_link_flags_windows(make_link_flags_args, flavor_msvc = False, use_direct_driver = use_direct_driver)

def _make_link_flags_darwin(make_link_flags_args, use_direct_driver):
    linker_input, use_pic, ambiguous_libs, include_link_flags, link_libraries_as_link_args = make_link_flags_args
    ret = []
    prefix = "" if use_direct_driver else "-Wl,"
    for lib in linker_input.libraries:
        if lib.alwayslink:
            ret.extend([
                ("-Clink-arg=%s-force_load" % (prefix)),
                ("-Clink-arg=%s%s" % (prefix, get_preferred_artifact(lib, use_pic).path)),
            ])
        elif include_link_flags:
            ret.extend(portable_link_flags(lib, use_pic, ambiguous_libs, get_lib_name_default, for_darwin = True))
    _add_user_link_flags(ret, linker_input)
    return _link_arg_compatible_link_flags(ret, link_libraries_as_link_args)

def _make_link_flags_default(make_link_flags_args, use_direct_driver):
    linker_input, use_pic, ambiguous_libs, include_link_flags, link_libraries_as_link_args = make_link_flags_args
    ret = []
    prefix = "" if use_direct_driver else "-Wl,"
    for lib in linker_input.libraries:
        if lib.alwayslink:
            ret.extend([
                ("-Clink-arg=%s--whole-archive" % prefix),
                ("-Clink-arg=%s" % get_preferred_artifact(lib, use_pic).path),
                ("-Clink-arg=%s--no-whole-archive" % prefix),
            ])
        elif include_link_flags:
            ret.extend(portable_link_flags(lib, use_pic, ambiguous_libs, get_lib_name_default))
    _add_user_link_flags(ret, linker_input)
    return _link_arg_compatible_link_flags(ret, link_libraries_as_link_args)

def _make_link_flags_default_indirect(make_link_flags_args):
    return _make_link_flags_default(make_link_flags_args, False)

def _make_link_flags_default_direct(make_link_flags_args):
    return _make_link_flags_default(make_link_flags_args, True)

def _make_link_flags_darwin_indirect(make_link_flags_args):
    return _make_link_flags_darwin(make_link_flags_args, False)

def _make_link_flags_darwin_direct(make_link_flags_args):
    return _make_link_flags_darwin(make_link_flags_args, True)

def _make_link_flags_windows_msvc_indirect(make_link_flags_args):
    return _make_link_flags_windows_msvc(make_link_flags_args, False)

def _make_link_flags_windows_msvc_direct(make_link_flags_args):
    return _make_link_flags_windows_msvc(make_link_flags_args, True)

def _make_link_flags_windows_gnu_indirect(make_link_flags_args):
    return _make_link_flags_windows_gnu(make_link_flags_args, False)

def _make_link_flags_windows_gnu_direct(make_link_flags_args):
    return _make_link_flags_windows_gnu(make_link_flags_args, True)

def _get_make_link_flag_funcs(target_os, target_abi, use_direct_link_driver):
    """Select the appropriate functions for producing link arguments and library names.

    Args:
        target_os (str): The target platform triple system component.
        target_abi (str): The target platform triple abi component.
        use_direct_link_driver (bool): Whether or not linking is done directly via
            a link driver (`rust-lld`, `lld`, `lld-link.exe`, etc) vs indirectly via
            a compiler (`gcc`, `clang`, `clang-cl.exe`, etc)

    Returns:
        tuple:
            - callable: The function for producing link args.
            - callable: The function for formatting link library names.
    """
    get_lib_name = get_lib_name_default

    if target_os == "windows":
        if target_abi == "msvc":
            make_link_flags = _make_link_flags_windows_msvc_direct if use_direct_link_driver else _make_link_flags_windows_msvc_indirect
            get_lib_name = get_lib_name_for_windows
        else:
            make_link_flags = _make_link_flags_windows_gnu_direct if use_direct_link_driver else _make_link_flags_windows_gnu_indirect
    elif target_os.startswith(("mac", "darwin", "ios")):
        make_link_flags = _make_link_flags_darwin_direct if use_direct_link_driver else _make_link_flags_darwin_indirect
    else:
        make_link_flags = _make_link_flags_default_direct if use_direct_link_driver else _make_link_flags_default_indirect

    return (make_link_flags, get_lib_name)

def _libraries_dirnames(linker_input, use_pic):
    return [get_preferred_artifact(lib, use_pic).dirname for lib in linker_input.libraries]

# Reuse these callbacks so Bazel can share depset fingerprints between actions.
def _libraries_dirnames_pic(linker_input):
    return _libraries_dirnames(linker_input, True)

def _libraries_dirnames_no_pic(linker_input):
    return _libraries_dirnames(linker_input, False)

def _staticlib_alwayslink_flags(linker_input, use_pic, ambiguous_libs):
    """Bundles alwayslink archives into a staticlib.

    Link flags hand an alwayslink archive to the linker as whole-archive args,
    but producing a staticlib runs no linker, so rustc drops them and the
    archive's objects never reach the output. rustc bundles every object of a
    `-lstatic` library into a staticlib, which is the same effect. Bazel names an
    alwayslink archive `.lo`, which `-lstatic=<name>` does not search for, hence
    `+verbatim`.
    """
    ret = []
    for lib in linker_input.libraries:
        if not lib.alwayslink or not (lib.static_library or lib.pic_static_library):
            continue
        artifact = get_preferred_artifact(lib, use_pic)
        if ambiguous_libs and artifact in ambiguous_libs:
            artifact = ambiguous_libs[artifact]
        ret.append("-lstatic:+verbatim=%s" % artifact.basename)
    return ret

def _add_native_link_flags(
        args,
        dep_info,
        linkstamp_outs,
        ambiguous_libs,
        crate_type,
        toolchain,
        cc_toolchain,
        feature_configuration,
        compilation_mode,
        use_direct_link_driver,
        include_link_flags = True,
        link_libraries_as_link_args = False,
        runtime_libs = None):
    """Adds linker flags for all dependencies of the current target.

    Args:
        args (Args): The Args struct for a ctx.action
        dep_info (DepInfo): Dependency Info provider
        linkstamp_outs (list): Linkstamp outputs of native dependencies
        ambiguous_libs (dict): Ambiguous libs, see `_disambiguate_libs`
        crate_type: Crate type of the current target
        toolchain (rust_toolchain): The current `rust_toolchain`
        cc_toolchain (CcToolchainInfo): The current `cc_toolchain`
        feature_configuration (FeatureConfiguration): feature configuration to use with cc_toolchain
        compilation_mode (bool): The compilation mode for this build.
        use_direct_link_driver (bool): Whether the linker is a direct driver (e.g. `ld`, `wasm-ld`) vs a wrapper (e.g. `clang`, `gcc`).
        include_link_flags (bool, optional): Whether to include flags like `-l` that instruct the linker to search for a library.
        link_libraries_as_link_args (bool, optional): Emit library search flags through linker args instead of
            rustc's `-lstatic`/`-ldylib` forms.
        runtime_libs (depset[File], optional): Runtime libraries from the C++ toolchain
            selected for `crate_type`.
    """
    if crate_type in ["lib", "rlib"]:
        return

    use_pic = should_use_pic(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        crate_type = crate_type,
        compilation_mode = compilation_mode,
        toolchain = toolchain,
    )

    make_link_flags, get_lib_name = _get_make_link_flag_funcs(
        target_os = toolchain.target_os,
        target_abi = toolchain.target_abi,
        use_direct_link_driver = use_direct_link_driver,
    )
    static_runtime_link_format = "-Clink-arg=-l%s" if link_libraries_as_link_args else "-lstatic=%s"

    args.add_all(
        dep_info.transitive_noncrates,
        map_each = _libraries_dirnames_pic if use_pic else _libraries_dirnames_no_pic,
        uniquify = True,
        format_each = "-Lnative=%s",
    )
    if ambiguous_libs:
        # If there are ambiguous libs, the disambiguation symlinks to them are
        # all created in the same directory. Add it to the library search
        # path. Pass a `File` (not a `dirname` string) through `add_all` +
        # `map_each = _get_dirname` so Bazel can rewrite this argv entry
        # under path mapping; otherwise, raw `.dirname` strings remain at
        # the un-mapped `bazel-out/<config>/bin/...` location and the
        # path-mapped Rustc action can't find the symlinks.
        args.add_all(
            [ambiguous_libs.values()[0]],
            map_each = _get_dirname,
            format_each = "-Lnative=%s",
        )

    # Construct each input's tuple during expansion instead of retaining all
    # tuples in Args. The closure captures only the callback and shared options.
    args.add_all(
        dep_info.transitive_noncrates,
        map_each = lambda linker_input: make_link_flags((
            linker_input,
            use_pic,
            ambiguous_libs,
            include_link_flags,
            link_libraries_as_link_args,
        )),
        allow_closure = True,
    )
    if crate_type == "staticlib" and include_link_flags and not link_libraries_as_link_args:
        args.add_all(
            dep_info.transitive_noncrates,
            map_each = lambda linker_input: _staticlib_alwayslink_flags(linker_input, use_pic, ambiguous_libs),
            allow_closure = True,
        )

    # The stamp embeds the configured binary name. Only the object File
    # passed to rustc here needs to follow this action's path mapping.
    args.add_all(linkstamp_outs, format_each = "-Clink-args=%s")

    if cc_toolchain:
        if runtime_libs == None:
            fail("runtime_libs must be provided when linking {}".format(crate_type))

        if crate_type in ["dylib", "cdylib"]:
            args.add_all(
                runtime_libs,
                map_each = _get_dirname,
                format_each = "-Lnative=%s",
            )
            if include_link_flags:
                # rustc places `-ldylib` entries before Rust rlibs. With
                # `--as-needed`, that can drop runtime libraries such as
                # libunwind before libstd references them, so pass these as
                # explicit linker args instead.
                if toolchain.target_os == "windows" and not link_libraries_as_link_args:
                    args.add_all(
                        runtime_libs,
                        map_each = get_lib_name,
                        format_each = "-ldylib=%s",
                    )
                else:
                    args.add_all(
                        runtime_libs,
                        format_each = "-Clink-arg=%s",
                    )
        else:
            args.add_all(
                runtime_libs,
                map_each = _get_dirname,
                format_each = "-Lnative=%s",
            )
            if include_link_flags:
                args.add_all(
                    runtime_libs,
                    map_each = get_lib_name,
                    format_each = static_runtime_link_format,
                )

def _get_out_dir_path(file):
    """Return the path suitable for `--out-dir=<value>`.

    For a file output (rlib/binary), the containing directory. For a directory
    output (rustdoc HTML tree), the directory itself — rustdoc writes into
    `<--out-dir>/<crate_name>/`, and we want that inside the declared directory.

    Args:
        file (File): The crate's output File.

    Returns:
        str: Directory path to hand to `--out-dir=`.
    """
    return file.path if file.is_directory else file.dirname

def _get_crate_root_path(args):
    """Get the path to the crate root.

    Args:
        args (tuple[File, str]): A tuple containing:
            - File: The crate root file or directory.
            - str: The path to the root source file if the first element is a directory.

    Returns:
        str: The path to the crate root.
    """
    file, root_path = args
    if file.is_directory:
        return paths.join(file.path, root_path)
    else:
        return file.path

def _get_dirname(file):
    """A helper function for `_add_native_link_flags`.

    Args:
        file (File): The target file

    Returns:
        str: Directory name of `file`
    """
    return file.dirname

def _collect_per_crate_rustc_flags(ctx, crate_root, per_crate_rustc_flags):
    """Return all matching per-crate rustc flags.

    Args:
        ctx (ctx): The source rule's context object
        crate_root (File): The root file of the crate
        per_crate_rustc_flags (list): A list of per_crate_rustc_flag values

    Returns:
        List[str]: matching per-crate rustc flags
    """

    flags = []

    for per_crate_rustc_flag in per_crate_rustc_flags:
        at_index = per_crate_rustc_flag.find("@")
        if at_index == -1:
            fail("per_crate_rustc_flag '{}' does not follow the expected format: prefix_filter@flag".format(per_crate_rustc_flag))

        prefix_filter = per_crate_rustc_flag[:at_index]
        flag = per_crate_rustc_flag[at_index + 1:]
        if not flag:
            fail("per_crate_rustc_flag '{}' does not follow the expected format: prefix_filter@flag".format(per_crate_rustc_flag))

        if matches_prefix_filter(ctx.label, crate_root.path, prefix_filter):
            flags.append(flag)

    return flags

def _error_format_impl(ctx):
    """Implementation of the `error_format` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the ErrorFormatInfo provider
    """
    raw = ctx.build_setting_value
    if raw not in _error_format_values:
        fail("{} expected a value in `{}` but got `{}`".format(
            ctx.label,
            _error_format_values,
            raw,
        ))
    return [ErrorFormatInfo(error_format = raw)]

error_format = rule(
    doc = (
        "Change the [--error-format](https://doc.rust-lang.org/rustc/command-line-arguments.html#option-error-format) " +
        "flag from the command line with `--@rules_rust//rust/settings:error_format`. See rustc documentation for valid values."
    ),
    implementation = _error_format_impl,
    build_setting = config.string(flag = True),
)

def get_error_format(attr, attr_name):
    if hasattr(attr, attr_name):
        return getattr(attr, attr_name)[ErrorFormatInfo].error_format
    return "human"

def _always_enable_metadata_output_groups_impl(ctx):
    """Implementation of the `always_enable_metadata_output_groups` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the AlwaysEnableMetadataOutputGroupsInfo provider
    """
    return [AlwaysEnableMetadataOutputGroupsInfo(
        always_enable_metadata_output_groups = ctx.build_setting_value,
    )]

always_enable_metadata_output_groups = rule(
    doc = (
        "Setting this flag from the command line with `--@rules_rust//rust/settings:always_enable_metadata_output_groups` " +
        "will cause all rules to generate the `metadata` and `rustc_rmeta_output` output groups, " +
        "rather than the default behavior of only generated them for libraries when pipelined " +
        "compilation is enabled."
    ),
    implementation = _always_enable_metadata_output_groups_impl,
    build_setting = config.bool(flag = True),
)

def _rustc_output_diagnostics_impl(ctx):
    """Implementation of the `rustc_output_diagnostics` rule

    Args:
        ctx (ctx): The rule's context object

    Returns:
        list: A list containing the RustcOutputDiagnosticsInfo provider
    """
    return [RustcOutputDiagnosticsInfo(
        rustc_output_diagnostics = ctx.build_setting_value,
    )]

rustc_output_diagnostics = rule(
    doc = (
        "Setting this flag from the command line with `--@rules_rust//rust/settings:rustc_output_diagnostics` " +
        "makes rules_rust save rustc json output(suitable for consumption by rust-analyzer) in a file. " +
        "These are accessible via the `rustc_rmeta_output` (for pipelined compilation or if " +
        "`always_enable_metadata_output_groups` is enabled) and `rustc_output` output groups. " +
        "You can find these using `bazel cquery`"
    ),
    implementation = _rustc_output_diagnostics_impl,
    build_setting = config.bool(flag = True),
)

def _extra_rustc_env_impl(ctx):
    env_vars = parse_env_strings(ctx.build_setting_value)
    return ExtraRustcEnvInfo(extra_rustc_env = env_vars)

extra_rustc_env = rule(
    doc = (
        "Add additional environment variables to rustc in non-exec configuration using " +
        "`--@rules_rust//rust/settings:extra_rustc_env=FOO=bar`. Multiple values may be specified."
    ),
    implementation = _extra_rustc_env_impl,
    build_setting = config.string_list(flag = True),
)

def _extra_rustc_flags_impl(ctx):
    return ExtraRustcFlagsInfo(extra_rustc_flags = ctx.build_setting_value)

extra_rustc_flags = rule(
    doc = (
        "Add additional rustc_flags from the command line with `--@rules_rust//rust/settings:extra_rustc_flags`. " +
        "This flag should only be used for flags that need to be applied across the entire build. For options that " +
        "apply to individual crates, use the rustc_flags attribute on the individual crate's rule instead. NOTE: " +
        "These flags not applied to the exec configuration (proc-macros, cargo_build_script, etc); " +
        "use `--@rules_rust//rust/settings:extra_exec_rustc_flags` to apply flags to the exec configuration."
    ),
    implementation = _extra_rustc_flags_impl,
    build_setting = config.string_list(flag = True),
)

def _extra_rustc_flag_impl(ctx):
    return ExtraRustcFlagsInfo(extra_rustc_flags = [f for f in ctx.build_setting_value if f != ""])

extra_rustc_flag = rule(
    doc = (
        "Add additional rustc_flag from the command line with `--@rules_rust//rust/settings:extra_rustc_flag`. " +
        "Multiple uses are accumulated and appended after the extra_rustc_flags."
    ),
    implementation = _extra_rustc_flag_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
    attrs = {"scope": attr.string()},
)

def _extra_exec_rustc_flags_impl(ctx):
    return ExtraExecRustcFlagsInfo(extra_exec_rustc_flags = ctx.build_setting_value)

extra_exec_rustc_flags = rule(
    doc = (
        "Add additional rustc_flags in the exec configuration from the command line with `--@rules_rust//rust/settings:extra_exec_rustc_flags`. " +
        "This flag should only be used for flags that need to be applied across the entire build. " +
        "These flags only apply to the exec configuration (proc-macros, cargo_build_script, etc)."
    ),
    implementation = _extra_exec_rustc_flags_impl,
    attrs = {"scope": attr.string(default = "universal")},
    build_setting = config.string_list(flag = True),
)

def _extra_exec_rustc_env_impl(ctx):
    env_vars = parse_env_strings(ctx.build_setting_value)
    return ExtraExecRustcEnvInfo(extra_exec_rustc_env = env_vars)

extra_exec_rustc_env = rule(
    doc = (
        "Add additional environment variables to rustc in non-exec configuration using " +
        "`--@rules_rust//rust/settings:extra_exec_rustc_env=FOO=bar`. Multiple values may be specified."
    ),
    implementation = _extra_exec_rustc_env_impl,
    build_setting = config.string_list(flag = True),
)

def _extra_exec_rustc_flag_impl(ctx):
    return ExtraExecRustcFlagsInfo(extra_exec_rustc_flags = [f for f in ctx.build_setting_value if f != ""])

extra_exec_rustc_flag = rule(
    doc = (
        "Add additional rustc_flags in the exec configuration from the command line with `--@rules_rust//rust/settings:extra_exec_rustc_flag`. " +
        "Multiple uses are accumulated and appended after the extra_exec_rustc_flags."
    ),
    implementation = _extra_exec_rustc_flag_impl,
    attrs = {"scope": attr.string(default = "universal")},
    build_setting = config.string_list(flag = True, repeatable = True),
)

def _per_crate_rustc_flag_impl(ctx):
    return PerCrateRustcFlagsInfo(per_crate_rustc_flags = [f for f in ctx.build_setting_value if f != ""])

per_crate_rustc_flag = rule(
    doc = (
        "Add additional rustc_flag to matching crates from the command line with `--@rules_rust//rust/settings:per_crate_rustc_flag`. " +
        "The expected flag format is prefix_filter@flag, where any crate with a label or execution path starting with the prefix filter will be built with the given flag. " +
        "The label matching uses the canonical form of the label (i.e //package:label_name). " +
        "The execution path is the relative path to your workspace directory including the base name (including extension) of the crate root. " +
        "This flag is not applied to the exec configuration (proc-macros, cargo_build_script, etc). " +
        "Multiple uses are accumulated."
    ),
    implementation = _per_crate_rustc_flag_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
)

def _no_std_impl(ctx):
    value = str(ctx.attr._no_std[BuildSettingInfo].value)
    if is_exec_configuration(ctx):
        return [config_common.FeatureFlagInfo(value = "off")]
    return [config_common.FeatureFlagInfo(value = value)]

no_std = rule(
    doc = (
        "No std; we need this so that we can distinguish between host and exec"
    ),
    attrs = {
        "_no_std": attr.label(default = "//rust/settings:no_std"),
    },
    implementation = _no_std_impl,
)

def _zself_profile_events_impl(ctx):
    events = []
    for val in ctx.build_setting_value:
        if not val:
            continue
        if "@" in val:
            pattern, event_types = val.split("@", 1)
            events.append((pattern, event_types))
        else:
            fail("zself_profile_events '{}' does not follow the expected format: prefix_filter@comma_separated_flag".format(val))
    return [UnstableSelfProfileInfo(events = events)]

zself_profile_events = rule(
    doc = (
        "Passes -Zself-profile and -Zself-profile-events flags to matching Rust crates." +
        "This feature allows end-users to profile rustc compiler performance on specific crates " +
        "using rustc's self-profiler. Because these flags are unstable, using them requires a " +
        "nightly compiler toolchain. The setting is configured from the command line via " +
        "`--@rules_rust//rust/settings:zself_profile_events`." +
        "The expected value format is `<prefix_filter>@<events_specification>`. Multiple uses of " +
        "this flag are accumulated, however only first <events_specification> will be applied for same" +
        "<prefix_filter>." +
        "If the target prefix matches with <prefix_filter>, `-Zself-profile` and `-Zself-profile-events` " +
        "with values as `<crate_name>.self-profile/` and <events_specification> respectively " +
        "is passed to rustc compiler. The generated profile files (e.g., `.mm_profdata`) are placed" +
        "under `bazel-out/bin/path/to/package/crate_name_self-profile/` which can be seen by passing" +
        " `--output_groups=self_profile` flag." +
        "blaze build //my/project:my_lib \\" +
        "--@rules_rust//rust/settings:zself_profile_events=//my/project@all \\" +
        "--output_groups=self_profile"
    ),
    implementation = _zself_profile_events_impl,
    build_setting = config.string_list(flag = True, repeatable = True),
)
