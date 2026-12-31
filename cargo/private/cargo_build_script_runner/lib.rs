// Copyright 2018 The Bazel Authors. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//    http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

//! Parse the output of a cargo build.rs script and generate a list of flags and
//! environment variable for the build.
use std::io::{BufRead, BufReader, Read};
use std::path::Path;
use std::process::{Command, Output};

pub const SUPPRESS_WARNINGS_ENV: &str = "RULES_RUST_SUPPRESS_BUILD_SCRIPT_WARNINGS";

const DEP_OUT_DIR: &str = "${pwd}/${out_dir}";

// Keep the original separator and suffix, including a trailing slash.
fn strip_dir_prefix<'a>(value: &'a str, dir: &str) -> Option<&'a str> {
    value
        .strip_prefix(dir)
        .filter(|tail| tail.is_empty() || tail.starts_with(std::path::is_separator))
}

pub mod cargo_manifest_dir;
#[path = "../../../util/process_wrapper/cargo_roots.rs"]
pub mod cargo_roots;
pub mod vfs_overlay;

#[derive(Debug, PartialEq, Eq)]
pub struct CompileAndLinkFlags {
    pub compile_flags: String,
    pub link_flags: String,
    pub link_search_paths: String,
    /// `-Clink-arg`s that apply only when the crate is built as a cdylib
    /// (`cargo::rustc-cdylib-link-arg`). The consuming rule gates these on the
    /// crate type, and propagates them transitively to cdylibs (matching cargo).
    pub cdylib_link_flags: String,
    /// Binary-scoped arguments in emission order, encoded as `BIN=-Clink-arg=FLAG`
    /// per line. An empty `BIN` applies to all binaries; the process wrapper
    /// selects named arguments before substituting execution paths.
    pub bin_link_flags: String,
}

impl CompileAndLinkFlags {
    /// Check the two serialized files omitted from BuildInfo by the opt-in.
    pub fn check_no_transitive_link_flags(&self) -> Result<(), &'static str> {
        if !self.link_search_paths.is_empty() {
            return Err("allow_transitive_path_mapping conflicts with rustc-link-search");
        }
        if !self.cdylib_link_flags.is_empty() {
            return Err("allow_transitive_path_mapping conflicts with rustc-link-arg-cdylib or rustc-cdylib-link-arg");
        }
        Ok(())
    }
}

/// Enum containing all the considered return value from the script
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BuildScriptOutput {
    /// cargo::rustc-link-lib
    LinkLib(String),
    /// cargo::rustc-link-search
    LinkSearch(String),
    /// cargo::rustc-cfg
    Cfg(String),
    /// cargo::rustc-flags
    Flags(String),
    /// cargo::rustc-link-arg
    LinkArg(String),
    /// cargo::rustc-cdylib-link-arg
    CdylibLinkArg(String),
    /// cargo::rustc-link-arg-bins
    BinLinkArg(String),
    /// cargo::rustc-link-arg-bin=BIN=FLAG
    NamedBinLinkArg { name: String, flag: String },
    /// cargo::rustc-env
    Env(String),
    /// cargo::VAR=VALUE
    DepEnv(String),
}

impl BuildScriptOutput {
    pub fn nonhermetic_absolute_paths(
        outputs: &[BuildScriptOutput],
        exec_root: &str,
        out_dir: &str,
    ) -> Vec<String> {
        outputs
            .iter()
            .filter_map(|output| {
                let (directive, original_value, redacted_value) = match output {
                    BuildScriptOutput::LinkSearch(value) => (
                        "rustc-link-search",
                        value,
                        Self::redact_paths(value, exec_root, out_dir),
                    ),
                    BuildScriptOutput::Env(value) => (
                        "rustc-env",
                        value,
                        Self::redact_paths(value, exec_root, out_dir),
                    ),
                    BuildScriptOutput::DepEnv(value) => (
                        "metadata",
                        value,
                        Self::redact_paths(value, exec_root, out_dir),
                    ),
                    _ => return None,
                };
                let value = match output {
                    BuildScriptOutput::LinkSearch(_) => redacted_value
                        .split_once('=')
                        .map_or(redacted_value.as_str(), |(_, path)| path),
                    BuildScriptOutput::Env(_) | BuildScriptOutput::DepEnv(_) => redacted_value
                        .split_once('=')
                        .map_or("", |(_, value)| value),
                    _ => unreachable!(),
                };
                if Self::contains_existing_absolute_path(value) {
                    Some(format!("cargo::{directive}={original_value}"))
                } else {
                    None
                }
            })
            .collect()
    }

    fn contains_existing_absolute_path(value: &str) -> bool {
        let path_exists_and_is_rooted = |candidate: &str| {
            let candidate = candidate.trim_matches(|character: char| {
                character.is_ascii_whitespace()
                    || matches!(character, '\'' | '"' | ',' | '(' | ')' | '[' | ']')
            });
            let path = Path::new(candidate);
            path.has_root() && path.exists()
        };

        if path_exists_and_is_rooted(value) {
            return true;
        }

        value
            .split(|character: char| {
                character.is_ascii_whitespace() || matches!(character, ';' | '\x1f')
            })
            .any(|token| {
                if path_exists_and_is_rooted(token) {
                    return true;
                }
                if token.contains("://") {
                    return false;
                }
                std::env::split_paths(token).any(|component| {
                    let component = component.to_string_lossy();
                    if path_exists_and_is_rooted(&component) {
                        return true;
                    }
                    component.char_indices().any(|(index, _)| {
                        let prefix = &component[..index];
                        (prefix.starts_with('-') || prefix.ends_with('='))
                            && path_exists_and_is_rooted(&component[index..])
                    })
                })
            })
    }

    /// Converts a line into a [BuildScriptOutput] enum.
    ///
    /// Examples
    /// ```rust
    /// assert_eq!(BuildScriptOutput::new("cargo::rustc-link-lib=lib"), Some(BuildScriptOutput::LinkLib("lib".to_owned())));
    /// ```
    fn new(line: &str, emit_warnings: bool) -> Option<BuildScriptOutput> {
        let split = line.splitn(2, '=').collect::<Vec<_>>();
        if split.len() <= 1 {
            // Not a cargo directive.
            return None;
        }
        let param = split[1].trim().to_owned();
        let cargo_instruction_name = {
            if split[0].starts_with("cargo::") {
                &split[0][7..]
            } else if split[0].starts_with("cargo:") {
                &split[0][6..]
            } else {
                // Not a cargo directive.
                return None;
            }
        };

        match cargo_instruction_name {
            "rustc-link-lib" => Some(BuildScriptOutput::LinkLib(param)),
            "rustc-link-search" => Some(BuildScriptOutput::LinkSearch(param)),
            "rustc-cfg" => Some(BuildScriptOutput::Cfg(param)),
            "rustc-flags" => Some(BuildScriptOutput::Flags(param)),
            "rustc-link-arg" => Some(BuildScriptOutput::LinkArg(param)),
            "rustc-env" => Some(BuildScriptOutput::Env(param)),
            "rerun-if-changed" | "rerun-if-env-changed" =>
            // Ignored because Bazel will re-run if those change all the time.
            {
                None
            }
            "warning" => {
                if emit_warnings {
                    eprint!("Build Script Warning: {}", split[1]);
                }
                None
            }
            "metadata" => {
                // cargo::metadata=KEY=VALUE is forwarded to dependents as
                // DEP_<links>_<KEY>=<VALUE> by Cargo.
                if let Some((key, value)) = param.split_once('=') {
                    Some(BuildScriptOutput::DepEnv(format!(
                        "{}={}",
                        key.to_uppercase().replace('-', "_"),
                        value.trim()
                    )))
                } else {
                    // Keep legacy behavior for malformed metadata payloads.
                    Some(BuildScriptOutput::DepEnv(format!("METADATA={}", param)))
                }
            }
            // cargo::rustc-cdylib-link-arg=FLAG — Passes custom flags to a linker for cdylib crates.
            "rustc-cdylib-link-arg" | "rustc-link-arg-cdylib" => {
                Some(BuildScriptOutput::CdylibLinkArg(param))
            }
            // cargo::rustc-link-arg-bins=FLAG – Passes custom flags to a linker for binaries.
            "rustc-link-arg-bins" => Some(BuildScriptOutput::BinLinkArg(param)),
            "rustc-link-arg-bin" => {
                let Some((name, flag)) = param.split_once('=') else {
                    eprintln!("Warning: rustc-link-arg-bin requires BIN=FLAG");
                    return None;
                };
                if name.is_empty() {
                    eprintln!("Warning: rustc-link-arg-bin requires a nonempty binary name");
                    return None;
                }
                Some(BuildScriptOutput::NamedBinLinkArg {
                    name: name.to_owned(),
                    flag: flag.to_owned(),
                })
            }
            _ => {
                // cargo::KEY=VALUE — Metadata, used by links scripts.
                Some(BuildScriptOutput::DepEnv(format!(
                    "{}={}",
                    cargo_instruction_name.to_uppercase().replace('-', "_"),
                    param
                )))
            }
        }
    }

    /// Converts a [BufReader] into a vector of [BuildScriptOutput] enums.
    fn outputs_from_reader<T: Read>(
        mut reader: BufReader<T>,
        emit_warnings: bool,
    ) -> Vec<BuildScriptOutput> {
        let mut result = Vec::<BuildScriptOutput>::new();
        let mut buf = Vec::new();
        while reader
            .read_until(b'\n', &mut buf)
            .expect("Cannot read line")
            != 0
        {
            // like cargo, ignore any lines that are not valid utf8
            if let Ok(line) = String::from_utf8(buf.clone()) {
                if let Some(bso) = BuildScriptOutput::new(&line, emit_warnings) {
                    result.push(bso);
                }
            }
            buf.clear();
        }
        result
    }

    /// Take a [Command], execute it and converts its input into a vector of [BuildScriptOutput]
    pub fn outputs_from_command(
        cmd: &mut Command,
        emit_warnings: bool,
    ) -> Result<(Vec<BuildScriptOutput>, Output), Output> {
        let child_output = cmd
            .output()
            .unwrap_or_else(|e| panic!("Unable to start command:\n{:#?}\n{:?}", cmd, e));
        if child_output.status.success() {
            let reader = BufReader::new(child_output.stdout.as_slice());
            let output = Self::outputs_from_reader(reader, emit_warnings);
            Ok((output, child_output))
        } else {
            Err(child_output)
        }
    }

    /// Convert a vector of [BuildScriptOutput] into a list of environment variables.
    pub fn outputs_to_env(
        outputs: &[BuildScriptOutput],
        exec_root: &str,
        out_dir: &str,
        directive_path_roots: &[&str],
    ) -> String {
        outputs
            .iter()
            .filter_map(|x| {
                if let BuildScriptOutput::Env(env) = x {
                    let record = env
                        .split_once('=')
                        .and_then(|(key, value)| {
                            Self::encode_directive_path(value, exec_root, directive_path_roots)
                                .map(|path| format!("{key}={path}"))
                        })
                        .unwrap_or_else(|| Self::redact_paths(env, exec_root, out_dir));
                    Some(Self::escape_for_serializing(record))
                } else {
                    None
                }
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// Only a leading path under this script's OUT_DIR, generated data or
    /// a directory from dependency metadata can be rebound. Embedded paths
    /// (including further entries in a list) can still depend on the layout.
    pub fn outputs_to_dep_env(
        outputs: &[BuildScriptOutput],
        crate_links: &str,
        exec_root: &str,
        out_dir_abs: &str,
        directive_path_roots: &[&str],
    ) -> String {
        let prefix = format!("DEP_{}_", crate_links.replace('-', "_").to_uppercase());
        outputs
            .iter()
            .filter_map(|x| {
                if let BuildScriptOutput::DepEnv(env) = x {
                    let (key, value) = env.split_once('=').expect("DepEnv is a KEY=VALUE record");
                    let record = match strip_dir_prefix(value, out_dir_abs) {
                        Some(suffix) => {
                            let suffix = Self::redact_dir_suffix(suffix, exec_root);
                            format!("{key}={DEP_OUT_DIR}{suffix}")
                        }
                        None => Self::encode_directive_path(value, exec_root, directive_path_roots)
                            .map(|path| format!("{key}={path}"))
                            .unwrap_or_else(|| Self::redact_exec_root(env, exec_root)),
                    };
                    Some(format!("{prefix}{}", Self::escape_for_serializing(record)))
                } else {
                    None
                }
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// The full `${pwd}/${out_dir}` prefix is reserved in owned metadata,
    /// even without mapping. Supplied files retain their usual `${pwd}`
    /// expansion. A bare `${out_dir}` always remains literal.
    pub fn resolve_dep_env_value(
        value: &str,
        exec_root: &Path,
        owners: &[String],
    ) -> Result<String, &'static str> {
        if let Some(suffix) = strip_dir_prefix(value, DEP_OUT_DIR) {
            match owners {
                [] => (),
                [dir] => {
                    let suffix = suffix.replace("${pwd}", &exec_root.to_string_lossy());
                    return Ok(format!("{}{suffix}", exec_root.join(dir).display()));
                }
                _ => return Err("ambiguous OUT_DIR"),
            }
        }
        Ok(value.replace("${pwd}", &exec_root.to_string_lossy()))
    }

    /// Convert a vector of [BuildScriptOutput] into a flagfile.
    pub fn outputs_to_flags(
        outputs: &[BuildScriptOutput],
        exec_root: &str,
        out_dir: &str,
        directive_path_roots: &[&str],
    ) -> CompileAndLinkFlags {
        let mut compile_flags = Vec::new();
        let mut link_flags = Vec::new();
        let mut link_search_paths = Vec::new();
        let mut cdylib_link_flags = Vec::new();
        let mut bin_link_flags = Vec::new();

        // An object or search directory may belong to a different script.
        // Leave paths embedded in linker-specific syntax such as -Wl,... opaque.
        let link_arg = |value: &str| {
            let (prefix, path) = cargo_roots::link_arg_path(value);
            let path = Self::encode_directive_path(path, exec_root, directive_path_roots)
                .unwrap_or_else(|| Self::redact_paths(path, exec_root, out_dir));
            format!("{prefix}{path}")
        };

        for flag in outputs {
            match flag {
                BuildScriptOutput::Cfg(e) => compile_flags.push(format!("--cfg={e}")),
                BuildScriptOutput::Flags(e) => {
                    // A -L argument in rustc-flags belongs to this crate only.
                    // Encode its directory without promoting it to a transitive search.
                    let encoded = Self::encode_link_search(e, exec_root, directive_path_roots);
                    compile_flags
                        .push(encoded.unwrap_or_else(|| Self::redact_paths(e, exec_root, out_dir)));
                }
                BuildScriptOutput::LinkArg(e) => compile_flags.push(link_arg(e)),
                BuildScriptOutput::CdylibLinkArg(e) => cdylib_link_flags.push(link_arg(e)),
                BuildScriptOutput::BinLinkArg(e) => {
                    bin_link_flags.push(format!("={}", link_arg(e)))
                }
                BuildScriptOutput::NamedBinLinkArg { name, flag } => {
                    bin_link_flags.push(format!("{name}={}", link_arg(flag)));
                }
                BuildScriptOutput::LinkLib(e) => link_flags.push(format!("-l{e}")),
                BuildScriptOutput::LinkSearch(e) => {
                    let arg = format!("-L{e}");
                    let encoded = Self::encode_link_search(&arg, exec_root, directive_path_roots);
                    link_search_paths.push(
                        encoded.unwrap_or_else(|| Self::redact_paths(&arg, exec_root, out_dir)),
                    );
                }
                _ => {}
            }
        }

        CompileAndLinkFlags {
            compile_flags: compile_flags.join("\n"),
            link_flags: Self::redact_paths(&link_flags.join("\n"), exec_root, out_dir),
            link_search_paths: link_search_paths.join("\n"),
            cdylib_link_flags: cdylib_link_flags.join("\n"),
            bin_link_flags: bin_link_flags.join("\n"),
        }
    }

    fn encode_link_search(arg: &str, exec_root: &str, roots: &[&str]) -> Option<String> {
        let (prefix, path) = cargo_roots::search_path(arg)?;
        Self::encode_directive_path(path, exec_root, roots).map(|path| format!("{prefix}{path}"))
    }

    /// Only rebind a leading absolute path with the same spelling as the
    /// execroot and Bazel's generated directory. Relative paths, changed
    /// separators, symlink aliases, paths escaping the directory and embedded
    /// paths retain the existing redaction and may remain layout-dependent.
    /// The leading `${pwd}/${cargo_data:N}` form is reserved in indexed files.
    fn encode_directive_path(path: &str, exec_root: &str, roots: &[&str]) -> Option<String> {
        let path = path
            .strip_prefix(exec_root)?
            .strip_prefix(std::path::is_separator)?;
        roots.iter().enumerate().find_map(|(index, root)| {
            let suffix = path.strip_prefix(root)?;
            if !cargo_roots::is_within_root(suffix) {
                return None;
            }
            let suffix = Self::redact_dir_suffix(suffix, exec_root);
            Some(format!("${{pwd}}/${{cargo_data:{index}}}{suffix}"))
        })
    }

    // Keep the separator even if the relative path starts with the same
    // components as the execroot.
    fn redact_dir_suffix(suffix: &str, exec_root: &str) -> String {
        if suffix.is_empty() {
            return String::new();
        }
        let (separator, relative) = suffix.split_at(1);
        format!("{separator}{}", Self::redact_exec_root(relative, exec_root))
    }

    fn redact_exec_root(value: &str, exec_root: &str) -> String {
        if exec_root.is_empty() {
            return value.to_owned();
        }
        if value == exec_root {
            return "${pwd}".to_owned();
        }

        value
            .replace(&format!("{exec_root}/"), "${pwd}/")
            .replace(&format!("{exec_root}\\"), "${pwd}\\")
            // Flags such as `--remap-path-prefix=<exec_root>=.` (which build
            // scripts see in CARGO_ENCODED_RUSTFLAGS and may echo back as
            // `cargo:rustc-env`) follow the exec root with `=`. Leaving it
            // unredacted bakes the per-action sandbox path into the output.
            .replace(&format!("{exec_root}="), "${pwd}=")
    }

    /// Keep the writer's directory symbolic. The wrapper resolves it in the
    /// reader's layout, using the flag file's owner for transitive flags.
    /// Raw flag readers must now bind `${out_dir}` per file instead of
    /// substituting a key containing the producer's configured path.
    /// This does not rebind paths owned by other build scripts or tools.
    fn redact_paths(value: &str, exec_root: &str, out_dir: &str) -> String {
        let with_pwd = Self::redact_exec_root(value, exec_root);
        if out_dir.is_empty() {
            with_pwd
        } else {
            with_pwd.replace(out_dir, "${out_dir}")
        }
    }

    // The process-wrapper treats trailing backslashes as escapes for following newlines.
    // If the env var ends with a backslash (and accordingly doesn't have a following newline),
    // escape it so that it doesn't get turned into a newline by the process-wrapper.
    //
    // Note that this code doesn't handle newlines in strings - that's because Cargo treats build
    // script output as single-line-oriented, so stops processing at the end of a line regardless.
    fn escape_for_serializing(mut value: String) -> String {
        if value.ends_with('\\') {
            value.push('\\');
        }
        value
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn from_read_buffer_to_env_and_flags_test_impl(buff: Cursor<&str>) {
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(result.len(), 13);
        assert_eq!(result[0], BuildScriptOutput::LinkLib("sdfsdf".to_owned()));
        assert_eq!(result[1], BuildScriptOutput::Env("FOO=BAR".to_owned()));
        assert_eq!(
            result[2],
            BuildScriptOutput::LinkSearch("/some/absolute/path/bleh".to_owned())
        );
        assert_eq!(result[3], BuildScriptOutput::Env("BAR=FOO".to_owned()));
        assert_eq!(result[4], BuildScriptOutput::Flags("-Lblah".to_owned()));
        assert_eq!(
            result[5],
            BuildScriptOutput::Cfg("feature=awesome".to_owned())
        );
        assert_eq!(
            result[6],
            BuildScriptOutput::DepEnv("VERSION=123".to_owned())
        );
        assert_eq!(
            result[7],
            BuildScriptOutput::DepEnv("VERSION_NUMBER=1010107f".to_owned())
        );
        assert_eq!(
            result[9],
            BuildScriptOutput::Env("SOME_PATH=/some/absolute/path/beep".to_owned())
        );
        assert_eq!(
            result[10],
            BuildScriptOutput::LinkArg("-weak_framework".to_owned())
        );
        assert_eq!(result[11], BuildScriptOutput::LinkArg("Metal".to_owned()));
        assert_eq!(
            result[12],
            BuildScriptOutput::Env("no_trailing_newline=true".to_owned())
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_dep_env(
                &result,
                "ssh2",
                "/some/absolute/path",
                "/some/absolute/path/out",
                &[],
            ),
            "DEP_SSH2_VERSION=123\nDEP_SSH2_VERSION_NUMBER=1010107f\nDEP_SSH2_INCLUDE_PATH=${pwd}/include".to_owned()
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_env(&result, "/some/absolute/path", "", &[]),
            "FOO=BAR\nBAR=FOO\nSOME_PATH=${pwd}/beep\nno_trailing_newline=true".to_owned()
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_flags(&result, "/some/absolute/path", "", &[]),
            CompileAndLinkFlags {
                // -Lblah was output as a rustc-flags, so even though it probably _should_ be a link
                // flag, we don't treat it like one.
                compile_flags:
                    "-Lblah\n--cfg=feature=awesome\n-Clink-arg=-weak_framework\n-Clink-arg=Metal"
                        .to_owned(),
                link_flags: "-lsdfsdf".to_owned(),
                link_search_paths: "-L${pwd}/bleh".to_owned(),
                cdylib_link_flags: "".to_owned(),
                bin_link_flags: "".to_owned(),
            }
        );
    }

    #[test]
    fn test_from_read_buffer_to_env_and_flags() {
        let buff = Cursor::new(
            "
cargo::rustc-link-lib=sdfsdf
cargo::rustc-env=FOO=BAR
cargo::rustc-link-search=/some/absolute/path/bleh
cargo::rustc-env=BAR=FOO
cargo::rustc-flags=-Lblah
cargo::rerun-if-changed=ignored
cargo::rustc-cfg=feature=awesome
cargo::version=123
cargo::version_number=1010107f
cargo::include_path=/some/absolute/path/include
cargo::rustc-env=SOME_PATH=/some/absolute/path/beep
cargo::rustc-link-arg=-weak_framework
cargo::rustc-link-arg=Metal
cargo::rustc-env=no_trailing_newline=true
non-cargo-prefixes::are-ignored=true
non-assignment-instructions-are-ignored",
        );
        from_read_buffer_to_env_and_flags_test_impl(buff);
    }

    #[test]
    fn transitive_path_mapping_rejects_only_exported_link_records() {
        let check = |line| {
            let output = BuildScriptOutput::new(line, false).unwrap();
            BuildScriptOutput::outputs_to_flags(&[output], "/exec", "out", &[])
                .check_no_transitive_link_flags()
        };
        assert!(check("cargo::rustc-link-search=native=lib").is_err());
        assert!(check("cargo::rustc-link-arg-cdylib=-Llib").is_err());
        assert!(check("cargo:rustc-cdylib-link-arg=-Llib").is_err());
        assert!(check("cargo:rustc-flags=-Lnative=lib").is_ok());
        assert!(check("cargo:rustc-link-arg-bins=-Llib").is_ok());
    }

    // https://github.com/bazelbuild/rules_rust/issues/4299
    #[test]
    fn scoped_link_args_preserve_names_order_and_paths() {
        let buff = Cursor::new(
            "cargo:rustc-cdylib-link-arg=-first\n\
             cargo::rustc-link-arg-cdylib=-second\n\
             cargo::rustc-link-arg-bins=-before\n\
             cargo::rustc-link-arg-bin=my-bin=/exec/out/file=with=equals\n\
             cargo:rustc-link-arg-bin=my_bin=-other\n\
             cargo::rustc-link-arg-bins=-after",
        );
        let result = BuildScriptOutput::outputs_from_reader(BufReader::new(buff), false);
        let flags = BuildScriptOutput::outputs_to_flags(&result, "/exec", "out", &[]);
        assert_eq!(
            flags.cdylib_link_flags,
            "-Clink-arg=-first\n-Clink-arg=-second"
        );
        assert_eq!(
            flags.bin_link_flags,
            "=-Clink-arg=-before\n\
             my-bin=-Clink-arg=${pwd}/${out_dir}/file=with=equals\n\
             my_bin=-Clink-arg=-other\n\
             =-Clink-arg=-after"
        );
        assert_eq!(flags.compile_flags, "");
        assert_eq!(flags.link_flags, "");
    }

    #[test]
    fn link_args_keep_their_scope_and_order_for_indexed_paths() {
        let lines = "cargo:rustc-link-arg=/exec/tree/main.o\n\
                     cargo:rustc-link-arg-cdylib=/exec/tree/shared.o\n\
                     cargo:rustc-link-arg-bins=/exec/tree/all.o\n\
                     cargo:rustc-link-arg-bin=app=/exec/tree/app.o\n\
                     cargo:rustc-link-arg-bin=app=-L/exec/tree\n\
                     cargo:rustc-link-arg-bin=app=-L/exec/out\n\
                     cargo:rustc-link-arg-bin=app=-lchoice";
        let outputs =
            BuildScriptOutput::outputs_from_reader(BufReader::new(Cursor::new(lines)), false);
        let flags = BuildScriptOutput::outputs_to_flags(&outputs, "/exec", "out", &["tree"]);
        assert_eq!(
            flags.compile_flags,
            "-Clink-arg=${pwd}/${cargo_data:0}/main.o"
        );
        assert_eq!(
            flags.cdylib_link_flags,
            "-Clink-arg=${pwd}/${cargo_data:0}/shared.o"
        );
        assert_eq!(
            flags.bin_link_flags,
            "=-Clink-arg=${pwd}/${cargo_data:0}/all.o\n\
             app=-Clink-arg=${pwd}/${cargo_data:0}/app.o\n\
             app=-Clink-arg=-L${pwd}/${cargo_data:0}\n\
             app=-Clink-arg=-L${pwd}/${out_dir}\n\
             app=-Clink-arg=-lchoice"
        );
    }

    #[test]
    fn malformed_named_binary_flags_do_not_become_unscoped_flags() {
        for line in [
            "cargo::rustc-link-arg-bin=oops",
            "cargo::rustc-link-arg-bin==-bad",
        ] {
            assert_eq!(BuildScriptOutput::new(line, false), None);
        }
    }

    /// Demonstrate that the old style single colon flags are all parsable
    #[test]
    fn test_legacy_from_read_buffer_to_env_and_flags() {
        let buff = Cursor::new(
            "
cargo:rustc-link-lib=sdfsdf
cargo:rustc-env=FOO=BAR
cargo:rustc-link-search=/some/absolute/path/bleh
cargo:rustc-env=BAR=FOO
cargo:rustc-flags=-Lblah
cargo:rerun-if-changed=ignored
cargo:rustc-cfg=feature=awesome
cargo:version=123
cargo:version_number=1010107f
cargo:include_path=/some/absolute/path/include
cargo:rustc-env=SOME_PATH=/some/absolute/path/beep
cargo:rustc-link-arg=-weak_framework
cargo:rustc-link-arg=Metal
cargo:rustc-env=no_trailing_newline=true
non-cargo-prefixes:are-ignored=true
non-assignment-instructions-are-ignored",
        );
        from_read_buffer_to_env_and_flags_test_impl(buff);
    }

    #[test]
    fn invalid_utf8() {
        let buff = Cursor::new(
            b"
cargo::rustc-env=valid1=1
cargo::rustc-env=invalid=\xc3\x28
cargo::rustc-env=valid2=2
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(result.len(), 2);
        assert_eq!(
            &BuildScriptOutput::outputs_to_env(&result, "/some/absolute/path", "", &[]),
            "valid1=1\nvalid2=2"
        );
    }

    /// Demonstrate that the old style single colon flags are all parsable
    #[test]
    fn invalid_utf8_legacy() {
        let buff = Cursor::new(
            b"
cargo:rustc-env=valid1=1
cargo:rustc-env=invalid=\xc3\x28
cargo:rustc-env=valid2=2
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(result.len(), 2);
        assert_eq!(
            &BuildScriptOutput::outputs_to_env(&result, "/some/absolute/path", "", &[]),
            "valid1=1\nvalid2=2"
        );
    }

    #[test]
    fn warning_lines_never_appear_in_outputs() {
        let lines = "cargo::warning=hello\ncargo::rustc-env=A=1\n";
        for emit_warnings in [true, false] {
            let result = BuildScriptOutput::outputs_from_reader(
                BufReader::new(Cursor::new(lines)),
                emit_warnings,
            );
            assert_eq!(result, vec![BuildScriptOutput::Env("A=1".to_owned())]);
        }
    }

    #[test]
    fn metadata_directive_maps_to_dep_env_key_value() {
        let reader = BufReader::new(Cursor::new("cargo::metadata=version_1_10_0=1\n"));
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            result,
            vec![BuildScriptOutput::DepEnv("VERSION_1_10_0=1".to_owned())]
        );
    }

    /// Build scripts that echo `CARGO_ENCODED_RUSTFLAGS` back (e.g. rav1e)
    /// must not leak the exec root through `--remap-path-prefix=<root>=.`,
    /// while a sibling path that merely shares the prefix stays untouched.
    #[test]
    fn exec_root_followed_by_equals_is_redacted() {
        let buff = Cursor::new(
            "
cargo::rustc-env=CARGO_ENCODED_RUSTFLAGS=--sysroot=/abs/exec_root/sysroot\x1f--remap-path-prefix=/abs/exec_root=.
cargo::rustc-env=OTHER=/abs/exec_root2/file.rs
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_env(&result, "/abs/exec_root", "", &[]),
            "CARGO_ENCODED_RUSTFLAGS=--sysroot=${pwd}/sysroot\x1f--remap-path-prefix=${pwd}=.\nOTHER=/abs/exec_root2/file.rs"
        );
    }

    /// Verify that a build-script-emitted env var that references the
    /// `out_dir` (e.g. `cargo::rustc-env=FOO=$OUT_DIR/bar`) is rewritten
    /// to use the `${out_dir}` substitution token. `process_wrapper`
    /// substitutes the token at action execution time using the value
    /// from its `--out-dir` arg, which is sourced from a `File`-typed
    /// `Args` entry on the rules_rust side and therefore picks up Bazel
    /// path mapping (`--experimental_output_paths=strip`) when the
    /// consumer Rustc action advertises `supports-path-mapping`.
    #[test]
    fn out_dir_in_env_value_is_redacted_to_substitution_token() {
        let buff = Cursor::new(
            "
cargo::rustc-env=FOO=/abs/exec_root/bazel-out/cfg/bin/_bs.out_dir/op.rs
cargo::rustc-env=BAR=/abs/exec_root/elsewhere/file.rs
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_env(
                &result,
                "/abs/exec_root",
                "bazel-out/cfg/bin/_bs.out_dir",
                &[],
            ),
            "FOO=${pwd}/${out_dir}/op.rs\nBAR=${pwd}/elsewhere/file.rs"
        );
    }

    #[test]
    fn relayed_paths_use_the_same_directory_in_env_and_metadata() {
        let outputs = [
            BuildScriptOutput::Env("HEADER=/exec/dep.out_dir/lib/../a=b.h".into()),
            BuildScriptOutput::DepEnv("HEADER=/exec/dep.out_dir/lib/../a=b.h".into()),
            BuildScriptOutput::Env("OWN=/exec/own.out_dir/value".into()),
            BuildScriptOutput::Env("TEXT=prefix:/exec/dep.out_dir/value".into()),
        ];
        let roots = ["another", "dep.out_dir"];
        assert_eq!(
            BuildScriptOutput::outputs_to_env(&outputs, "/exec", "own.out_dir", &roots),
            "HEADER=${pwd}/${cargo_data:1}/lib/../a=b.h\n\
             OWN=${pwd}/${out_dir}/value\n\
             TEXT=prefix:${pwd}/dep.out_dir/value"
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_dep_env(
                &outputs,
                "z",
                "/exec",
                "/exec/own.out_dir",
                &roots,
            ),
            "DEP_Z_HEADER=${pwd}/${cargo_data:1}/lib/../a=b.h"
        );
    }

    #[test]
    fn dep_env_relocates_only_leading_paths_under_owned_directories() {
        let buff = Cursor::new(
            "
cargo:include=/abs/exec_root/bazel-out/cfg/z.out_dir/include=a
cargo::metadata=root=/abs/exec_root/bazel-out/cfg/z.out_dir
cargo::metadata=sibling=/abs/exec_root/bazel-out/cfg/z.out_dir.other
cargo:header=/abs/exec_root/bazel-out/cfg/z.out_dir/abs/exec_rooted/header.h
cargo:nested=/abs/exec_root/bazel-out/cfg/z.out_dir/abs/exec_root/header.h
cargo:list=/abs/exec_root/bazel-out/cfg/z.out_dir/a:/abs/exec_root/other
cargo:token=${out_dir}
cargo:external=/abs/exec_root/bazel-out/cfg/data/include=a
cargo:suffix=/abs/exec_root/bazel-out/cfg/database
cargo:embedded=prefix:/abs/exec_root/bazel-out/cfg/data
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_dep_env(
                &result,
                "z",
                "/abs/exec_root",
                "/abs/exec_root/bazel-out/cfg/z.out_dir",
                &["bazel-out/cfg/data"],
            ),
            "DEP_Z_INCLUDE=${pwd}/${out_dir}/include=a\n\
             DEP_Z_ROOT=${pwd}/${out_dir}\n\
             DEP_Z_SIBLING=${pwd}/bazel-out/cfg/z.out_dir.other\n\
             DEP_Z_HEADER=${pwd}/${out_dir}/abs/exec_rooted/header.h\n\
             DEP_Z_NESTED=${pwd}/${out_dir}/abs/exec_root/header.h\n\
             DEP_Z_LIST=${pwd}/${out_dir}/a:${pwd}/other\n\
             DEP_Z_TOKEN=${out_dir}\n\
             DEP_Z_EXTERNAL=${pwd}/${cargo_data:0}/include=a\n\
             DEP_Z_SUFFIX=${pwd}/bazel-out/cfg/database\n\
             DEP_Z_EMBEDDED=prefix:${pwd}/bazel-out/cfg/data"
        );
    }

    #[test]
    fn dep_env_needs_a_unique_owner_only_for_symbolic_paths() {
        let root = Path::new("execroot");
        let owners = ["first".to_owned(), "second".to_owned()];
        let resolve = |value| BuildScriptOutput::resolve_dep_env_value(value, root, &owners);
        assert_eq!(resolve("${out_dir}"), Ok("${out_dir}".to_owned()));
        assert_eq!(
            resolve("${pwd}/${out_dir}/header.h"),
            Err("ambiguous OUT_DIR")
        );
        assert_eq!(
            BuildScriptOutput::resolve_dep_env_value("${pwd}/${out_dir}", root, &[]),
            Ok("execroot/${out_dir}".to_owned())
        );
    }

    #[test]
    fn out_dir_in_flags_is_independent_of_the_writer_layout() {
        let buff = Cursor::new(
            "
cargo:rustc-link-arg=/abs/exec_root/bazel-out/cfg/bin/pkg/_bs.out_dir/file.o
cargo::rustc-flags=-Lnative=/abs/exec_root/bazel-out/cfg/bin/pkg/_bs.out_dir/lib
cargo::rustc-link-search=/abs/exec_root/bazel-out/cfg/bin/pkg/_bs.out_dir
cargo::rustc-link-search=/abs/exec_root/other/path
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_flags(
                &result,
                "/abs/exec_root",
                "bazel-out/cfg/bin/pkg/_bs.out_dir",
                &[],
            ),
            CompileAndLinkFlags {
                compile_flags:
                    "-Clink-arg=${pwd}/${out_dir}/file.o\n-Lnative=${pwd}/${out_dir}/lib".to_owned(),
                link_flags: "".to_owned(),
                link_search_paths: "-L${pwd}/${out_dir}\n-L${pwd}/other/path".to_owned(),
                cdylib_link_flags: "".to_owned(),
                bin_link_flags: "".to_owned(),
            }
        );
    }

    #[test]
    fn link_search_paths_refer_to_generated_data_by_index() {
        let lines = "cargo:rustc-link-search=/exec/b/tree/lib=one\n\
                     cargo::rustc-link-search=native=/exec/a/tree\n\
                     cargo:rustc-link-search=dependency=/exec/a/tree/lib/../other\n\
                     cargo:rustc-link-search=framework=/exec/b/tree/with spaces/\n\
                     cargo:rustc-link-search=crate=/exec/b/tree/lib\n\
                     cargo:rustc-link-search=all=/exec/a/tree/exec/lib\n\
                     cargo:rustc-link-search=a/tree/lib\n\
                     cargo:rustc-link-search=/exec/a/tree.other\n\
                     cargo:rustc-link-search=/exec/a/tree/../sibling\n\
                     cargo:rustc-link-search=/exec/own/lib";
        let outputs =
            BuildScriptOutput::outputs_from_reader(BufReader::new(lines.as_bytes()), false);
        let roots = ["a/tree", "b/tree"];
        let flags = BuildScriptOutput::outputs_to_flags(&outputs, "/exec", "own", &roots);
        assert_eq!(
            flags.link_search_paths,
            "-L${pwd}/${cargo_data:1}/lib=one\n\
             -Lnative=${pwd}/${cargo_data:0}\n\
             -Ldependency=${pwd}/${cargo_data:0}/lib/../other\n\
             -Lframework=${pwd}/${cargo_data:1}/with spaces/\n\
             -Lcrate=${pwd}/${cargo_data:1}/lib\n\
             -Lall=${pwd}/${cargo_data:0}/exec/lib\n\
             -La/tree/lib\n\
             -L${pwd}/a/tree.other\n\
             -L${pwd}/a/tree/../sibling\n\
             -L${pwd}/${out_dir}/lib"
        );
    }

    #[test]
    fn nonhermetic_absolute_paths_are_detected() {
        let existing_path = std::env::current_dir().unwrap();
        assert!(existing_path.exists());
        let missing_path = std::env::temp_dir().join(format!(
            "rules_rust_nonhermetic_path_test_missing_{}",
            std::process::id()
        ));
        assert!(!missing_path.exists());
        let search_paths = std::env::join_paths([&missing_path, &existing_path])
            .unwrap()
            .to_string_lossy()
            .into_owned();
        let existing_path = existing_path.to_string_lossy();
        let missing_path = missing_path.to_string_lossy();

        let outputs = vec![
            BuildScriptOutput::LinkSearch("relative/path".to_owned()),
            BuildScriptOutput::LinkSearch(
                "native=/rules_rust_test_execroot/workspace/lib".to_owned(),
            ),
            BuildScriptOutput::LinkSearch("/rules_rust_test_execroot/bazel-out/out/lib".to_owned()),
            BuildScriptOutput::LinkSearch(missing_path.to_string()),
            BuildScriptOutput::LinkSearch(format!("framework={existing_path}")),
            BuildScriptOutput::LinkSearch(existing_path.to_string()),
            BuildScriptOutput::Env(
                "HERMETIC=/rules_rust_test_execroot/workspace/include".to_owned(),
            ),
            BuildScriptOutput::Env(format!("MISSING={missing_path}")),
            BuildScriptOutput::Env(format!("SYSTEM_HEADER={existing_path}")),
            BuildScriptOutput::Env(format!("SEARCH_PATHS={search_paths}")),
            BuildScriptOutput::Env(format!(
                "CARGO_ENCODED_RUSTFLAGS=-I{existing_path}\x1f-DOK=1"
            )),
            BuildScriptOutput::DepEnv(format!("ROOT={existing_path}")),
            BuildScriptOutput::Env("DOCS=https://example.com/a/path".to_owned()),
        ];

        assert_eq!(
            BuildScriptOutput::nonhermetic_absolute_paths(
                &outputs,
                "/rules_rust_test_execroot",
                "bazel-out/out",
            ),
            vec![
                format!("cargo::rustc-link-search=framework={existing_path}"),
                format!("cargo::rustc-link-search={existing_path}"),
                format!("cargo::rustc-env=SYSTEM_HEADER={existing_path}"),
                format!("cargo::rustc-env=SEARCH_PATHS={search_paths}"),
                format!("cargo::rustc-env=CARGO_ENCODED_RUSTFLAGS=-I{existing_path}\x1f-DOK=1"),
                format!("cargo::metadata=ROOT={existing_path}"),
            ]
        );
    }
}
