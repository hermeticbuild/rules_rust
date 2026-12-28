use std::{
    env, fs,
    path::{Path, PathBuf},
};

fn main() {
    let manifest = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    // Only the sibling input needs its crate-relative location. The repository-root
    // version file is opened by execpath and should not lengthen this directory.
    assert!(manifest.ends_with(Path::new("m").join("runfiles")));
    assert!(!fs::read(env::var_os("VERSION_FILE").unwrap())
        .unwrap()
        .is_empty());
    let shared = fs::read_to_string(manifest.join("../compile_data/data.txt")).unwrap();
    assert_eq!(shared.trim(), "La-Li-Lu-Le-Lo");
    assert!(manifest.join("data.txt").is_file());
}
