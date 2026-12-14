use std::{env, fs, path::PathBuf};

fn main() {
    let word = fs::read_to_string(env::var_os("DEP_JOINT_FILE").unwrap()).unwrap();
    let path = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("marker");
    fs::write(&path, format!("read-{word}")).unwrap();
    println!("cargo:rustc-env=READER_MARKER={}", path.display());
}
