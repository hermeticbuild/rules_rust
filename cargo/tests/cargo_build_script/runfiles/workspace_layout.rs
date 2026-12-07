use std::{env, fs, path::PathBuf};

fn main() {
    let manifest = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let shared = fs::read_to_string(manifest.join("../compile_data/data.txt")).unwrap();
    assert_eq!(shared.trim(), "La-Li-Lu-Le-Lo");
    assert!(manifest.join("data.txt").is_file());
}
