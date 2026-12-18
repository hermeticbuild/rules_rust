//! Path syntax and file bindings shared by the Cargo build script runner and compiler wrapper.

use std::collections::HashMap;
use std::path::{Component, Path};

/// Keep a joined -L in its original linker argument. Unlike rustc's -L,
/// the linker takes a directory directly, without a search kind.
pub fn link_arg_path(value: &str) -> (&str, &str) {
    match value.strip_prefix("-L") {
        Some(path) => ("-Clink-arg=-L", path),
        None => ("-Clink-arg=", value),
    }
}

/// Split a rustc search argument without treating '=' in a path as a kind.
pub fn search_path(arg: &str) -> Option<(&str, &str)> {
    let value = arg.strip_prefix("-L")?;
    let path = match value.split_once('=') {
        Some(("native" | "framework" | "dependency" | "crate" | "all", path)) => path,
        _ => value,
    };
    Some((&arg[..arg.len() - path.len()], path))
}

/// Keep the spelling of paths such as /lib/../include but never bind a
/// sibling or a path that would climb above the declared tree.
pub fn is_within_root(suffix: &str) -> bool {
    if !suffix.is_empty() && !suffix.starts_with(std::path::is_separator) {
        return false;
    }
    let mut depth = 0;
    for component in Path::new(suffix).components() {
        match component {
            Component::Normal(_) => depth += 1,
            Component::ParentDir if depth == 0 => return false,
            Component::ParentDir => depth -= 1,
            _ => (),
        }
    }
    true
}

pub fn file_bindings<'a, T: PartialEq>(
    bindings: &'a [String],
    usage: &str,
    parse: impl Fn(&'a str) -> Result<T, String>,
) -> Result<HashMap<&'a str, Option<T>>, String> {
    let mut files = HashMap::new();
    for pair in bindings.chunks(2) {
        let [path, value] = pair else {
            return Err(usage.into());
        };
        // Shared files are fine unless a token actually needs a unique owner.
        let value = parse(value)?;
        files
            .entry(path.as_str())
            .and_modify(|owner: &mut Option<T>| {
                if owner.as_ref() != Some(&value) {
                    *owner = None;
                }
            })
            .or_insert(Some(value));
    }
    Ok(files)
}

pub fn root_index(id: &str) -> Result<usize, String> {
    let invalid = || format!("invalid Cargo directory index {id:?}");
    if id.starts_with('+') || id.len() > 1 && id.starts_with('0') {
        return Err(invalid());
    }
    id.parse().map_err(|_| invalid())
}

pub type FileRoots<'a> = HashMap<&'a str, Option<Vec<usize>>>;

pub fn file_roots(cargo_file_roots: &[String]) -> Result<FileRoots<'_>, String> {
    file_bindings(
        cargo_file_roots,
        "--cargo-file-roots requires FILE IDS",
        |ids| {
            ids.split(',')
                .map(root_index)
                .collect::<Result<Vec<_>, _>>()
        },
    )
}

/// Translate a file-local position to this action's directory ID. Only
/// interpret the reserved prefix in files with an associated root table.
pub fn reference<'a>(
    file: &str,
    path: &'a str,
    ids: Option<&[usize]>,
) -> Result<Option<(usize, &'a str)>, String> {
    let Some(reference) = path.strip_prefix("${pwd}/${cargo_data:") else {
        return Ok(None);
    };
    let (index, suffix) = reference
        .split_once('}')
        .ok_or_else(|| format!("unterminated Cargo directory reference in {file}"))?;
    if !suffix.is_empty() && !suffix.starts_with(std::path::is_separator) {
        return Ok(None);
    }
    if !is_within_root(suffix) {
        return Err(format!("path escapes Cargo directory in {file}"));
    }
    let ids = ids.ok_or_else(|| format!("conflicting Cargo directories for {file}"))?;
    let id = ids
        .get(root_index(index)?)
        .ok_or_else(|| format!("unknown Cargo directory {index} in {file}"))?;
    Ok(Some((*id, suffix)))
}

// A dependency can advertise a directory the reader never opens. Keep
// its mapped path unless it could name a different artifact. Only an
// exact input can override that fallback, regardless of argument order.
#[derive(PartialEq, Eq, PartialOrd, Ord)]
pub enum RootKind {
    Default,
    Missing,
    Input,
}

pub type Bindings<'a> = HashMap<usize, (RootKind, &'a str)>;

pub fn bindings(bindings: &[String]) -> Result<Bindings<'_>, String> {
    let mut roots = HashMap::new();
    for binding in bindings {
        let mut fields = binding.splitn(3, ':');
        let kind = match fields.next() {
            Some("default") => RootKind::Default,
            Some("missing") => RootKind::Missing,
            Some("input") => RootKind::Input,
            _ => return Err(format!("invalid Cargo directory binding {binding}")),
        };
        let id = root_index(fields.next().ok_or("missing Cargo directory ID")?)?;
        let path = fields.next().ok_or("missing Cargo directory path")?;
        if let Some((previous, dir)) = roots.get(&id) {
            if *previous == kind && *dir != path {
                return Err(format!("conflicting Cargo directory {id}"));
            }
            if *previous >= kind {
                continue;
            }
        }
        roots.insert(id, (kind, path));
    }
    Ok(roots)
}

/// Keep `${pwd}` symbolic until the reader expands its other substitutions.
pub fn resolve_env(
    file: &str,
    value: &mut String,
    ids: Option<&[usize]>,
    roots: &Bindings<'_>,
) -> Result<(), String> {
    if let Some((id, suffix)) = reference(file, value, ids)? {
        let (_, dir) = roots
            .get(&id)
            .ok_or_else(|| format!("unbound Cargo directory {id} in {file}"))?;
        *value = format!("${{pwd}}/{dir}{suffix}");
    }
    Ok(())
}
