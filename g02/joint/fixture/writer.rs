use std::{env, fs, path::PathBuf};

fn main() {
    let path = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("marker");
    fs::write(&path, include_str!("word.txt").trim()).unwrap();
    println!("cargo:rustc-env=OWN_MARKER={}", path.display());
    println!("cargo::metadata=FILE={}", path.display());
}
