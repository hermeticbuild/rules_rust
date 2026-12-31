use std::collections::HashMap;
use std::env;
use std::fmt;
use std::fs::File;
use std::io::{self, Write};
use std::path::Path;
use std::process::exit;

use crate::cargo_roots::{
    self, file_bindings, reference, search_path, Bindings, FileRoots, RootKind,
};
use crate::flags::{FlagParseError, Flags, ParseOutcome};
use crate::rustc;
use crate::util::*;

#[derive(Debug)]
pub(crate) enum OptionError {
    FlagError(FlagParseError),
    Generic(String),
}

impl fmt::Display for OptionError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::FlagError(e) => write!(f, "error parsing flags: {e}"),
            Self::Generic(s) => write!(f, "{s}"),
        }
    }
}

#[derive(Debug)]
pub(crate) struct Options {
    // Contains the path to the child executable
    pub(crate) executable: String,
    // Contains arguments for the child process fetched from files.
    pub(crate) child_arguments: Vec<String>,
    // Absolute working directory used for `${pwd}` substitutions.
    pub(crate) working_dir: String,
    // Contains environment variables for the child process fetched from files.
    pub(crate) child_environment: HashMap<String, String>,
    // Compiler outputs checked for an embedded absolute working directory.
    pub(crate) check_output_for_working_dir: Vec<String>,
    // If set, create the specified file after the child process successfully
    // terminated its execution.
    pub(crate) touch_file: Option<String>,
    // If set to (source, dest) copies the source file to dest.
    pub(crate) copy_output: Option<(String, String)>,
    // If set, redirects the child process stdout to this file.
    pub(crate) stdout_file: Option<String>,
    // If set, empties the stdout file when the child process succeeds.
    pub(crate) discard_stdout_on_success: bool,
    // If set, redirects the child process stderr to this file.
    pub(crate) stderr_file: Option<String>,
    // If set, writes the child process exit code to this file and exits
    // successfully after the child process completes.
    pub(crate) captured_exit_code_file: Option<String>,
    // If set, also logs all unprocessed output from the rustc output to this file.
    // Meant to be used to get json output out of rustc for tooling usage.
    pub(crate) output_file: Option<String>,
    // This controls the output format of rustc messages.
    pub(crate) rustc_output_format: Option<rustc::ErrorFormat>,
}

pub(crate) fn options() -> Result<Options, OptionError> {
    // Process argument list until -- is encountered.
    // Everything after is sent to the child process.
    let mut subst_mapping_raw = None;
    let mut volatile_status_file_raw = None;
    let mut env_file_raw = None;
    let mut resolved_env_file_raw = None;
    let mut out_dir_raw = None;
    let mut prepend_path_raw = None;
    let mut arg_file_raw = None;
    let mut arg_file_out_dir_raw = None;
    let mut cargo_file_roots = None;
    let mut cargo_roots = None;
    let mut bin_arg_file_raw = None;
    let mut cargo_bin_name = None;
    let mut check_output_for_working_dir_raw = None;
    let mut touch_file = None;
    let mut copy_output_raw = None;
    let mut stdout_file = None;
    let mut discard_stdout_on_success_raw = None;
    let mut stderr_file = None;
    let mut captured_exit_code_file = None;
    let mut output_file = None;
    let mut rustc_output_format_raw = None;
    let mut flags = Flags::new();
    let mut require_explicit_unstable_features = None;
    flags.define_repeated_flag("--subst", "", &mut subst_mapping_raw);
    flags.define_flag("--volatile-status-file", "", &mut volatile_status_file_raw);
    flags.define_flag(
        "--resolved-env-file",
        "Resolved workspace stamp environment (JSON).",
        &mut resolved_env_file_raw,
    );
    flags.define_repeated_flag(
        "--env-file",
        "File(s) containing environment variables to pass to the child process.",
        &mut env_file_raw,
    );
    flags.define_flag(
        "--out-dir",
        "Path to the build script's output directory, exposed to the child \
         process as the `OUT_DIR` environment variable (with the action's \
         working directory prepended). Sourced from a `File`-typed `Args` \
         entry on the rules_rust side so the value is rewritten by Bazel \
         path mapping (`--experimental_output_paths=strip`) when the \
         action advertises `supports-path-mapping`.",
        &mut out_dir_raw,
    );
    flags.define_flag(
        "--prepend-path",
        "Directory to prepend to the child process's PATH.",
        &mut prepend_path_raw,
    );
    flags.define_repeated_flag(
        "--arg-file",
        "File(s) containing command line arguments to pass to the child process.",
        &mut arg_file_raw,
    );
    flags.define_repeated_flag(
        "--arg-file-out-dir",
        "FILE DIR: resolve a transitive argument file against its build script's OUT_DIR.",
        &mut arg_file_out_dir_raw,
    );
    flags.define_repeated_flag(
        "--cargo-file-roots",
        "FILE IDS: ordered directory IDs used by this Cargo environment or search file.",
        &mut cargo_file_roots,
    );
    flags.define_repeated_flag(
        "--cargo-root",
        "KIND:ID:PATH: a Cargo directory input or fallback for this compiler action.",
        &mut cargo_roots,
    );
    flags.define_repeated_flag(
        "--bin-arg-file",
        "Files containing BIN=ARG records; an empty BIN applies to every binary.",
        &mut bin_arg_file_raw,
    );
    flags.define_flag(
        "--cargo-bin-name",
        "Exact Cargo binary name used to select arguments from --bin-arg-file.",
        &mut cargo_bin_name,
    );
    flags.define_repeated_flag(
        "--check-output-for-working-dir",
        "Compiler output(s) checked for an embedded absolute working directory.",
        &mut check_output_for_working_dir_raw,
    );
    flags.define_flag(
        "--touch-file",
        "Create this file after the child process runs successfully.",
        &mut touch_file,
    );
    flags.define_repeated_flag("--copy-output", "", &mut copy_output_raw);
    flags.define_flag(
        "--stdout-file",
        "Redirect subprocess stdout in this file.",
        &mut stdout_file,
    );
    flags.define_flag(
        "--discard-stdout-on-success",
        "If true, empty the --stdout-file file when the subprocess exits with 0.",
        &mut discard_stdout_on_success_raw,
    );
    flags.define_flag(
        "--stderr-file",
        "Redirect subprocess stderr in this file.",
        &mut stderr_file,
    );
    flags.define_flag(
        "--captured-exit-code-file",
        "Write a numeric subprocess exit code to this file and exit successfully. If the subprocess is terminated by a signal, fail without writing the file.",
        &mut captured_exit_code_file,
    );
    flags.define_flag(
        "--output-file",
        "Log all unprocessed subprocess stderr in this file.",
        &mut output_file,
    );
    flags.define_flag(
        "--rustc-output-format",
        "The expected rustc output format. Valid values: json, rendered.",
        &mut rustc_output_format_raw,
    );
    flags.define_flag(
        "--require-explicit-unstable-features",
        "If set, an empty -Zallow-features= will be added to the rustc command line whenever no \
         other -Zallow-features= is present in the rustc flags.",
        &mut require_explicit_unstable_features,
    );

    let mut child_args = match flags
        .parse(env::args().collect())
        .map_err(OptionError::FlagError)?
    {
        ParseOutcome::Help(help) => {
            eprintln!("{help}");
            exit(0);
        }
        ParseOutcome::Parsed(p) => p,
    };
    let current_dir = std::env::current_dir()
        .map_err(|e| OptionError::Generic(format!("failed to get current directory: {e}")))?
        .to_str()
        .ok_or_else(|| OptionError::Generic("current directory not utf-8".to_owned()))?
        .to_owned();
    let output_base = {
        let external = std::path::Path::new(&current_dir).join("external");
        match std::fs::canonicalize(external) {
            Ok(canonical) => canonical
                .parent()
                .and_then(|p| p.to_str())
                .unwrap_or(&current_dir)
                .to_owned(),
            Err(_) => match std::fs::canonicalize(&current_dir) {
                Ok(canonical) => canonical
                    .parent()
                    .and_then(|p| p.parent())
                    .and_then(|p| p.to_str())
                    .unwrap_or(&current_dir)
                    .to_owned(),
                Err(_) => current_dir.clone(),
            },
        }
    };

    let exec_root = {
        let workspace_name = std::path::Path::new(&current_dir)
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("_main");
        format!("{}/execroot/{}", output_base, workspace_name)
    };

    let mut subst_mappings = subst_mapping_raw
        .unwrap_or_default()
        .into_iter()
        .map(|arg| {
            let (key, val) = arg.split_once('=').ok_or_else(|| {
                OptionError::Generic(format!("empty key for substitution '{arg}'"))
            })?;
            let v = if val == "${pwd}" {
                current_dir.as_str()
            } else if val == "${output_base}" {
                output_base.as_str()
            } else if val == "${exec_root}" {
                exec_root.as_str()
            } else {
                val
            }
            .to_owned();
            Ok((key.to_owned(), v))
        })
        .collect::<Result<Vec<(String, String)>, OptionError>>()?;
    if let Some(out_dir) = out_dir_raw.as_deref() {
        // Expose `--out-dir` as an `${out_dir}` substitution token so
        // that env values templated by `cargo_build_script_runner` (which
        // rewrites `$OUT_DIR/...` references in build-script-emitted
        // env vars to `${pwd}/${out_dir}/...`) resolve to the same path
        // we use for `OUT_DIR` itself. Sourcing this from `--out-dir`
        // (a `File`-typed `Args` entry on the rules_rust side) means the
        // value is rewritten by Bazel path mapping to the
        // `bazel-out/cfg/bin/...` prefix when the consuming action
        // advertises `supports-path-mapping`, keeping the env value in
        // sync with where the file is actually materialized.
        subst_mappings.push(("out_dir".to_owned(), out_dir.to_owned()));
    }
    let volatile_stamp_mappings = volatile_status_file_raw
        .map(read_volatile_status)
        .transpose()
        .map_err(OptionError::Generic)?
        .unwrap_or_default();
    let files = cargo_file_roots.unwrap_or_default();
    let roots = cargo_roots.unwrap_or_default();
    let file_roots = cargo_roots::file_roots(&files).map_err(OptionError::Generic)?;
    let bindings = cargo_roots::bindings(&roots).map_err(OptionError::Generic)?;
    let stamped = resolved_env_file_raw
        .as_deref()
        .map(crate::stamp_env::read_environment)
        .transpose()
        .map_err(OptionError::Generic)?
        .unwrap_or_default();
    let mut environment_file_block = env_from_files(
        env_file_raw.unwrap_or_default(),
        stamped,
        &file_roots,
        &bindings,
    )?;
    if let Some(out_dir) = out_dir_raw.as_deref() {
        // `OUT_DIR` is materialized here (rather than in the action's `env`
        // dict on the rules_rust side) so that the value can flow through
        // a `File`-typed `Args` entry. Bazel only rewrites `Args`-derived
        // argv strings under path mapping, so routing the path through
        // an explicit `--out-dir` arg keeps it correctly mapped to the
        // `bazel-out/cfg/bin/...` prefix when the action opts into
        // `supports-path-mapping`.
        //
        // Inserting into `environment_file_block` (which subsequently
        // overrides the inherited process env) makes this take precedence
        // over any stale `OUT_DIR` Bazel may have set on the action and
        // lets the existing `${pwd}` substitution in `environment_block`
        // handle the working-directory prefix.
        environment_file_block.insert("OUT_DIR".to_owned(), format!("${{pwd}}/{out_dir}"));
    }
    let mut file_arguments = args_from_file(
        arg_file_raw.unwrap_or_default(),
        &arg_file_out_dir_raw.unwrap_or_default(),
        &file_roots,
        &bindings,
        None,
    )?;
    if let Some(paths) = bin_arg_file_raw {
        let name = cargo_bin_name
            .as_deref()
            .filter(|name| !name.is_empty())
            .ok_or_else(|| {
                OptionError::Generic(
                    "--bin-arg-file requires a nonempty --cargo-bin-name".to_owned(),
                )
            })?;
        file_arguments.extend(args_from_file(
            paths,
            &[],
            &file_roots,
            &bindings,
            Some(name),
        )?);
    }
    // Process --copy-output
    let copy_output = copy_output_raw
        .map(|co| {
            if co.len() != 2 {
                return Err(OptionError::Generic(format!(
                    "\"--copy-output\" needs exactly 2 parameters, {} provided",
                    co.len()
                )));
            }
            let copy_source = &co[0];
            let copy_dest = &co[1];
            if copy_source == copy_dest {
                return Err(OptionError::Generic(format!(
                    "\"--copy-output\" source ({copy_source}) and dest ({copy_dest}) need to be different.",
                )));
            }
            Ok((copy_source.to_owned(), copy_dest.to_owned()))
        })
        .transpose()?;

    let rustc_output_format = rustc_output_format_raw
        .map(|v| match v.as_str() {
            "json" => Ok(rustc::ErrorFormat::Json),
            "rendered" => Ok(rustc::ErrorFormat::Rendered),
            _ => Err(OptionError::Generic(format!(
                "invalid --rustc-output-format '{v}'",
            ))),
        })
        .transpose()?;

    let discard_stdout_on_success = match discard_stdout_on_success_raw.as_deref() {
        None | Some("false") => false,
        Some("true") => true,
        Some(v) => {
            return Err(OptionError::Generic(format!(
                "invalid --discard-stdout-on-success '{v}'",
            )))
        }
    };
    if discard_stdout_on_success && stdout_file.is_none() {
        return Err(OptionError::Generic(
            "--discard-stdout-on-success requires --stdout-file".to_owned(),
        ));
    }

    // Prepare the environment variables, unifying those read from files with the ones
    // of the current process.
    let mut vars = environment_block(
        environment_file_block,
        &volatile_stamp_mappings,
        &subst_mappings,
    );

    if let Some(dir) = prepend_path_raw {
        let key = if cfg!(windows) && !vars.contains_key("PATH") {
            vars.keys()
                .find(|key| key.eq_ignore_ascii_case("PATH"))
                .cloned()
                .unwrap_or_else(|| "PATH".to_owned())
        } else {
            "PATH".to_owned()
        };
        let path = prepend_path(
            &Path::new(&current_dir).join(dir),
            vars.get(&key).map(String::as_str),
        )?;
        if cfg!(windows) {
            vars.retain(|name, _| !name.eq_ignore_ascii_case("PATH"));
        }
        vars.insert(key, path);
    }

    let require_explicit_unstable_features =
        require_explicit_unstable_features.is_some_and(|s| s == "true");

    // Append all the arguments fetched from files to those provided via command line.
    child_args.append(&mut file_arguments);
    let child_args = prepare_args(
        child_args,
        &subst_mappings,
        require_explicit_unstable_features,
        None,
        None,
    )?;
    // Split the executable path from the rest of the arguments.
    let (exec_path, args) = child_args.split_first().ok_or_else(|| {
        OptionError::Generic(
            "at least one argument after -- is required (the child process path)".to_owned(),
        )
    })?;

    Ok(Options {
        executable: exec_path.to_owned(),
        child_arguments: args.to_vec(),
        working_dir: current_dir,
        child_environment: vars,
        check_output_for_working_dir: check_output_for_working_dir_raw.unwrap_or_default(),
        touch_file,
        copy_output,
        stdout_file,
        discard_stdout_on_success,
        stderr_file,
        captured_exit_code_file,
        output_file,
        rustc_output_format,
    })
}

// A search with no matching input can be skipped. An explicit linker
// operand is required and must never silently disappear.
fn resolve_cargo_arg(
    file: &str,
    arg: String,
    ids: Option<&[usize]>,
    inputs: &Bindings<'_>,
) -> Result<Option<String>, OptionError> {
    let link_arg = arg.strip_prefix("-Clink-arg=");
    let (prefix, path) = if let Some(value) = link_arg {
        cargo_roots::link_arg_path(value)
    } else if let Some(search) = search_path(&arg) {
        search
    } else {
        return Ok(Some(arg));
    };
    let Some((id, suffix)) = reference(file, path, ids).map_err(OptionError::Generic)? else {
        return Ok(Some(arg));
    };
    // Only environment values can use an absent directory's fallback path.
    Ok(match inputs.get(&id) {
        Some((RootKind::Input, path)) => Some(format!("{prefix}${{pwd}}/{path}{suffix}")),
        _ if link_arg.is_some() => {
            return Err(OptionError::Generic(format!(
                "missing Cargo directory {id} for linker argument {arg} in {file}"
            )));
        }
        _ => None,
    })
}

fn args_from_file(
    paths: Vec<String>,
    bindings: &[String],
    file_roots: &FileRoots<'_>,
    inputs: &Bindings<'_>,
    bin_name: Option<&str>,
) -> Result<Vec<String>, OptionError> {
    let file_dirs = file_bindings(bindings, "--arg-file-out-dir requires FILE DIR", Ok)
        .map_err(OptionError::Generic)?;

    let mut args = vec![];
    for path in paths.iter() {
        let lines = read_file_to_array(path).map_err(|err| {
            OptionError::Generic(format!(
                "{} while processing args from file paths: {:?}",
                err, paths
            ))
        })?;
        let owner = file_dirs.get(path.as_str());
        let roots = file_roots.get(path.as_str());
        let lines = match bin_name {
            Some(name) => select_binary_args(lines, name)?,
            None => lines,
        };
        for mut line in lines {
            if let Some(ids) = roots {
                let Some(resolved) = resolve_cargo_arg(path, line, ids.as_deref(), inputs)? else {
                    continue;
                };
                line = resolved;
            }
            if let Some(owner) = owner {
                if line.contains("${out_dir}") {
                    let dir = owner.ok_or_else(|| {
                        OptionError::Generic(format!("ambiguous OUT_DIR for {path}"))
                    })?;
                    line = line.replace("${out_dir}", dir);
                }
            }
            args.push(line);
        }
    }
    Ok(args)
}

// Keep the selector out of rustc's arguments and preserve the script's ordering.
// Split only once: linker flags commonly contain additional equals signs.
fn select_binary_args(records: Vec<String>, name: &str) -> Result<Vec<String>, OptionError> {
    let mut args = Vec::new();
    for record in records {
        let (selector, arg) = record.split_once('=').ok_or_else(|| {
            OptionError::Generic("binary argument file requires BIN=ARG records".to_owned())
        })?;
        if selector.is_empty() || selector == name {
            args.push(arg.to_owned());
        }
    }
    Ok(args)
}

pub(crate) fn env_from_files(
    paths: Vec<String>,
    stamped: HashMap<String, String>,
    file_roots: &FileRoots<'_>,
    roots: &Bindings<'_>,
) -> Result<HashMap<String, String>, OptionError> {
    let mut env_vars = HashMap::new();
    let mut owners = HashMap::new();
    for path in &paths {
        let ids = file_roots.get(path.as_str());
        let lines = read_file_to_array(path).map_err(OptionError::Generic)?;
        for line in lines.into_iter() {
            let (k, v) = line
                .split_once('=')
                .ok_or_else(|| OptionError::Generic("environment file invalid".to_owned()))?;
            if let Some(ids) = ids {
                owners.insert(k.to_owned(), (path, ids));
            } else {
                owners.remove(k);
            }
            env_vars.insert(k.to_owned(), v.to_owned());
        }
    }
    // A stable stamp can change a suffix inside a Cargo path. Apply it
    // before rebinding, keeping the winning file's identity for each key.
    env_vars.extend(stamped);
    for (key, (path, ids)) in owners {
        let value = env_vars.get_mut(&key).unwrap();
        cargo_roots::resolve_env(path, value, ids.as_deref(), roots)
            .map_err(OptionError::Generic)?;
    }
    Ok(env_vars)
}

fn is_allow_features_flag(arg: &str) -> bool {
    arg.starts_with("-Zallow-features=") || arg.starts_with("allow-features=")
}

fn prepare_arg(mut arg: String, subst_mappings: &[(String, String)]) -> String {
    for (f, replace_with) in subst_mappings {
        let from = format!("${{{f}}}");
        arg = arg.replace(&from, replace_with);
    }
    arg
}

/// Apply substitutions to the given param file. Returns true iff any allow-features flags were found.
fn prepare_param_file(
    filename: &str,
    subst_mappings: &[(String, String)],
    read_file: &mut impl FnMut(&str) -> Result<Vec<String>, OptionError>,
    write_to_file: &mut impl FnMut(&str) -> Result<(), OptionError>,
) -> Result<bool, OptionError> {
    fn process_file(
        filename: &str,
        subst_mappings: &[(String, String)],
        read_file: &mut impl FnMut(&str) -> Result<Vec<String>, OptionError>,
        write_to_file: &mut impl FnMut(&str) -> Result<(), OptionError>,
    ) -> Result<bool, OptionError> {
        let mut has_allow_features_flag = false;
        for arg in read_file(filename)? {
            let arg = prepare_arg(arg, subst_mappings);
            has_allow_features_flag |= is_allow_features_flag(&arg);
            if let Some(arg_file) = arg.strip_prefix('@') {
                has_allow_features_flag |=
                    process_file(arg_file, subst_mappings, read_file, write_to_file)?;
            } else {
                write_to_file(&arg)?;
            }
        }
        Ok(has_allow_features_flag)
    }
    let has_allow_features_flag = process_file(filename, subst_mappings, read_file, write_to_file)?;
    Ok(has_allow_features_flag)
}

/// Apply substitutions to the provided arguments, recursing into param files.
#[allow(clippy::type_complexity)]
fn prepare_args(
    args: Vec<String>,
    subst_mappings: &[(String, String)],
    require_explicit_unstable_features: bool,
    read_file: Option<&mut dyn FnMut(&str) -> Result<Vec<String>, OptionError>>,
    mut write_file: Option<&mut dyn FnMut(&str, &str) -> Result<(), OptionError>>,
) -> Result<Vec<String>, OptionError> {
    let mut allowed_features = false;
    let mut processed_args = Vec::<String>::new();

    let mut read_file_wrapper = |s: &str| read_file_to_array(s).map_err(OptionError::Generic);
    let mut read_file = read_file.unwrap_or(&mut read_file_wrapper);

    for arg in args.into_iter() {
        let arg = prepare_arg(arg, subst_mappings);
        if let Some(param_file) = arg.strip_prefix('@') {
            let expanded_file = format!("{param_file}.expanded");
            let format_err = |err: io::Error| {
                OptionError::Generic(format!(
                    "{} writing path: {:?}, current directory: {:?}",
                    err,
                    expanded_file,
                    std::env::current_dir()
                ))
            };

            enum Writer<'f, F: FnMut(&str, &str) -> Result<(), OptionError>> {
                Function(&'f mut F),
                BufWriter(io::BufWriter<File>),
            }
            let mut out = match write_file {
                Some(ref mut f) => Writer::Function(f),
                None => Writer::BufWriter(io::BufWriter::new(
                    File::create(&expanded_file).map_err(format_err)?,
                )),
            };
            let mut write_to_file = |s: &str| -> Result<(), OptionError> {
                match out {
                    Writer::Function(ref mut f) => f(&expanded_file, s),
                    Writer::BufWriter(ref mut bw) => writeln!(bw, "{s}").map_err(format_err),
                }
            };

            // Note that substitutions may also apply to the param file path!
            let (file, allowed) = prepare_param_file(
                param_file,
                subst_mappings,
                &mut read_file,
                &mut write_to_file,
            )
            .map(|af| (format!("@{expanded_file}"), af))?;
            allowed_features |= allowed;
            processed_args.push(file);
        } else {
            allowed_features |= is_allow_features_flag(&arg);
            processed_args.push(arg);
        }
    }
    if !allowed_features && require_explicit_unstable_features {
        processed_args.push("-Zallow-features=".to_string());
    }
    Ok(processed_args)
}

fn environment_block(
    environment_file_block: HashMap<String, String>,
    volatile_stamp_mappings: &[(String, String)],
    subst_mappings: &[(String, String)],
) -> HashMap<String, String> {
    // Taking all environment variables from the current process
    // and sending them down to the child process
    let mut environment_variables: HashMap<String, String> = std::env::vars().collect();
    // Have the last values added take precedence over the first.
    // This is simpler than needing to track duplicates and explicitly override
    // them.
    environment_variables.extend(environment_file_block);
    for (f, replace_with) in volatile_stamp_mappings {
        for value in environment_variables.values_mut() {
            let from = format!("{{{f}}}");
            let new = value.replace(from.as_str(), replace_with);
            *value = new;
        }
    }
    for (f, replace_with) in subst_mappings {
        for value in environment_variables.values_mut() {
            let from = format!("${{{f}}}");
            let new = value.replace(from.as_str(), replace_with);
            *value = new;
        }
    }
    environment_variables
}

fn prepend_path(dir: &Path, existing: Option<&str>) -> Result<String, OptionError> {
    let existing = existing.filter(|path| !path.is_empty());
    env::join_paths(
        std::iter::once(dir.to_path_buf()).chain(existing.into_iter().flat_map(env::split_paths)),
    )
    .map(|path| path.to_string_lossy().into_owned())
    .map_err(|e| OptionError::Generic(format!("unable to prepend directory to PATH: {e}")))
}

#[cfg(test)]
mod test {
    use super::*;
    use std::path::PathBuf;

    #[test]
    fn cargo_searches_use_file_local_positions_and_skip_absent_inputs() {
        let tmp = PathBuf::from(env::var_os("TEST_TMPDIR").unwrap());
        let first = tmp.join("first.linksearchpaths").display().to_string();
        let second = tmp.join("second.linksearchpaths").display().to_string();
        std::fs::write(
            &first,
            "-Lnative=${pwd}/${cargo_data:0}/lib\n-L${pwd}/${cargo_data:1}/lib/../lib=a\n-Lmanual",
        )
        .unwrap();
        std::fs::write(&second, "-Lframework=${pwd}/${cargo_data:0}").unwrap();
        let files = vec![first.clone(), second.clone()];
        let bindings = [first, "0,1".into(), second, "2,1".into()];
        let inputs = [
            "input:2:second".into(),
            "input:1:first:x y".into(),
            "missing:0:unstaged".into(),
        ];
        let dirs = cargo_roots::bindings(&inputs).unwrap();
        let roots = cargo_roots::file_roots(&bindings).unwrap();
        let args = args_from_file(files.clone(), &[], &roots, &dirs, None).unwrap();
        assert_eq!(
            args,
            [
                "-L${pwd}/first:x y/lib/../lib=a",
                "-Lmanual",
                "-Lframework=${pwd}/second",
            ]
        );
        let mut conflicting = bindings.to_vec();
        conflicting.extend([files[0].clone(), "1,0".into()]);
        let conflicts = cargo_roots::file_roots(&conflicting).unwrap();
        assert!(args_from_file(files, &[], &conflicts, &dirs, None).is_err());
    }

    #[test]
    fn select_binary_before_resolving_required_linker_inputs() {
        let tmp = PathBuf::from(env::var_os("TEST_TMPDIR").unwrap());
        let path = tmp.join("named.binlinkflags").display().to_string();
        std::fs::write(
            &path,
            "other=-Clink-arg=${pwd}/${cargo_data:0}/missing.o\n\
             unstaged=-Clink-arg=-L${pwd}/${cargo_data:0}\n\
             chosen=-Clink-arg=-L${pwd}/${cargo_data:1}/lib\n\
             =-Clink-arg=${pwd}/${cargo_data:1}/lib=a.o",
        )
        .unwrap();
        let files = [path.clone(), "0,1".into()];
        let roots = cargo_roots::file_roots(&files).unwrap();
        let inputs = ["default:0:absent".into(), "input:1:staged".into()];
        let dirs = cargo_roots::bindings(&inputs).unwrap();
        let read = |name| args_from_file(vec![path.clone()], &[], &roots, &dirs, Some(name));
        assert_eq!(
            read("chosen").unwrap(),
            [
                "-Clink-arg=-L${pwd}/staged/lib",
                "-Clink-arg=${pwd}/staged/lib=a.o"
            ]
        );
        assert!(read("other").is_err());
        assert!(read("unstaged").is_err());
    }

    #[test]
    fn cargo_env_uses_the_winning_files_roots_after_stamping() {
        let tmp = PathBuf::from(env::var_os("TEST_TMPDIR").unwrap());
        let cargo = tmp.join("cargo.env").display().to_string();
        let user = tmp.join("user.env").display().to_string();
        std::fs::write(
            &cargo,
            "PATH_A=${pwd}/${cargo_data:1}/{STABLE_LABEL}/a.h\nPATH_B=${pwd}/${cargo_data:0}\nPATH_C=${pwd}/${cargo_data:0}",
        )
        .unwrap();
        std::fs::write(&user, "PATH_C=${pwd}/${cargo_data:0}/literal").unwrap();
        let bindings = [cargo.clone(), "1,0".into()];
        let inputs = ["input:0:mapped".into(), "missing:1:configured".into()];
        let stamped =
            HashMap::from([("PATH_A".into(), "${pwd}/${cargo_data:1}/release/a.h".into())]);
        let vars = env_from_files(
            vec![cargo, user],
            stamped,
            &cargo_roots::file_roots(&bindings).unwrap(),
            &cargo_roots::bindings(&inputs).unwrap(),
        )
        .unwrap();
        assert_eq!(vars["PATH_A"], "${pwd}/mapped/release/a.h");
        assert_eq!(vars["PATH_B"], "${pwd}/configured");
        assert_eq!(vars["PATH_C"], "${pwd}/${cargo_data:0}/literal");
    }

    #[test]
    fn invalid_cargo_searches_are_never_silently_omitted() {
        let resolve =
            |arg: &str| resolve_cargo_arg("search", arg.into(), Some(&[0]), &HashMap::new());
        for arg in [
            "-L${pwd}/${cargo_data:1}",
            "-L${pwd}/${cargo_data:+0}",
            "-L${pwd}/${cargo_data:0",
            "-L${pwd}/${cargo_data:0}/../other",
        ] {
            assert!(resolve(arg).is_err(), "{}", arg);
        }
        for arg in [
            "-L${pwd}/${cargo_data:0}suffix",
            "-Lunknown=${pwd}/${cargo_data:0}",
            "-Cfoo=${pwd}/${cargo_data:0}",
        ] {
            assert_eq!(resolve(arg).unwrap().as_deref(), Some(arg));
        }
    }

    #[test]
    fn test_prepend_path() {
        let dir = Path::new("toolchain bin");
        let existing = env::join_paths(["user bin", "system bin"]).unwrap();
        let path = prepend_path(dir, existing.to_str()).unwrap();
        assert_eq!(
            env::split_paths(&path).collect::<Vec<_>>(),
            ["toolchain bin", "user bin", "system bin"].map(PathBuf::from),
        );
        assert_eq!(prepend_path(dir, None).unwrap(), "toolchain bin");
        assert_eq!(prepend_path(dir, Some("")).unwrap(), "toolchain bin");
    }

    // https://github.com/bazelbuild/rules_rust/issues/4299
    #[test]
    fn binary_args_match_exact_names_and_preserve_order() {
        let records = [
            "=-Clink-arg=first",
            "my-bin=-Clink-arg=${pwd}/${out}/file=with=equals",
            "my_bin=-Clink-arg=other",
            "=-Clink-arg=last",
        ];
        let args = select_binary_args(records.map(str::to_owned).to_vec(), "my-bin").unwrap();
        assert_eq!(
            args,
            [
                "-Clink-arg=first",
                "-Clink-arg=${pwd}/${out}/file=with=equals",
                "-Clink-arg=last"
            ]
        );
        let args = prepare_args(
            args,
            &[
                ("pwd".to_owned(), "/exec".to_owned()),
                ("out".to_owned(), "mapped/out".to_owned()),
            ],
            false,
            None,
            None,
        )
        .unwrap();
        assert_eq!(args[1], "-Clink-arg=/exec/mapped/out/file=with=equals");
        assert_eq!(
            select_binary_args(records.map(str::to_owned).to_vec(), "my_bin").unwrap(),
            ["-Clink-arg=first", "-Clink-arg=other", "-Clink-arg=last"]
        );
        assert!(select_binary_args(vec!["invalid".to_owned()], "my-bin").is_err());
    }

    #[test]
    fn test_enforce_allow_features_flag_user_didnt_say() {
        let args = vec!["rustc".to_string()];
        let subst_mappings: Vec<(String, String)> = vec![];
        let args = prepare_args(args, &subst_mappings, true, None, None).unwrap();
        assert_eq!(
            args,
            vec!["rustc".to_string(), "-Zallow-features=".to_string(),]
        );
    }

    #[test]
    fn test_enforce_allow_features_flag_user_requested_something() {
        let args = vec![
            "rustc".to_string(),
            "-Zallow-features=whitespace_instead_of_curly_braces".to_string(),
        ];
        let subst_mappings: Vec<(String, String)> = vec![];
        let args = prepare_args(args, &subst_mappings, true, None, None).unwrap();
        assert_eq!(
            args,
            vec![
                "rustc".to_string(),
                "-Zallow-features=whitespace_instead_of_curly_braces".to_string(),
            ]
        );
    }

    #[test]
    fn test_enforce_allow_features_flag_user_requested_something_in_param_file() {
        let mut written_files = HashMap::<String, String>::new();
        let mut read_files = HashMap::<String, Vec<String>>::new();
        read_files.insert(
            "rustc_params".to_string(),
            vec!["-Zallow-features=whitespace_instead_of_curly_braces".to_string()],
        );

        let mut read_file = |filename: &str| -> Result<Vec<String>, OptionError> {
            read_files
                .get(filename)
                .cloned()
                .ok_or_else(|| OptionError::Generic(format!("file not found: {}", filename)))
        };
        let mut write_file = |filename: &str, content: &str| -> Result<(), OptionError> {
            if let Some(v) = written_files.get_mut(filename) {
                v.push_str(content);
            } else {
                written_files.insert(filename.to_owned(), content.to_owned());
            }
            Ok(())
        };

        let args = vec!["rustc".to_string(), "@rustc_params".to_string()];
        let subst_mappings: Vec<(String, String)> = vec![];

        let args = prepare_args(
            args,
            &subst_mappings,
            true,
            Some(&mut read_file),
            Some(&mut write_file),
        );

        assert_eq!(
            args.unwrap(),
            vec!["rustc".to_string(), "@rustc_params.expanded".to_string(),]
        );

        assert_eq!(
            written_files,
            HashMap::<String, String>::from([(
                "rustc_params.expanded".to_string(),
                "-Zallow-features=whitespace_instead_of_curly_braces".to_string()
            )])
        );
    }
}
