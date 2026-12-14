use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    let get = |key| env::var(key).unwrap();
    assert_eq!(get("SUPPLIED"), "foo\nbar");
    assert_eq!(get("DEP_PRODUCER_FIRST"), "end\\");
    assert_eq!(get("DEP_PRODUCER_SECOND"), "end\\\\");
    assert_eq!(get("DEP_PRODUCER_LAST"), "sentinel");
    assert!(fs::read_to_string("Cargo.toml")
        .unwrap()
        .contains("real-manifest"));
    assert!(Command::new(get("RUSTC"))
        .arg("--version")
        .output()
        .unwrap()
        .status
        .success());
    let out = PathBuf::from(get("OUT_DIR"));
    fs::write(out.join("value.h"), "#define PROBE 91\n").unwrap();
    let dir = PathBuf::from(get("DEP_PRODUCER_INCLUDE"));
    let header = fs::read_to_string(dir.join("value.h")).unwrap();
    assert_eq!(
        header,
        fs::read_to_string(get("DEP_PRODUCER_HEADER")).unwrap()
    );
    let number: i32 = header
        .strip_prefix("#define PROBE ")
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    fs::write(
        out.join("constant.rs"),
        format!("const HEADER: i32 = {number};"),
    )
    .unwrap();
    fs::write(out.join("reader.c"), "int reader_value(void) { return 7; }").unwrap();
    let object = out.join("reader.o");
    assert!(Command::new(get("CC"))
        .arg("-c")
        .arg(out.join("reader.c"))
        .arg("-o")
        .arg(&object)
        .status()
        .unwrap()
        .success());
    println!("cargo:rustc-link-arg={}", object.display());
}
