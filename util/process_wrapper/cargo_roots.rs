//! Path syntax shared by the Cargo build script runner and the compiler wrapper.

use std::path::{Component, Path};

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
