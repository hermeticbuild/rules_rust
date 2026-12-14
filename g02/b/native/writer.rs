use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    let dir = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    fs::write(dir.join("value.h"), "#define PROBE 17\n").unwrap();
    fs::write(dir.join("value.c"), "int native_value(void) { return 53; }").unwrap();
    let compiler = env::var_os("CC").unwrap();
    let archiver = env::var_os("AR").unwrap();
    assert!(Command::new(compiler)
        .arg("-c")
        .arg(dir.join("value.c"))
        .arg("-o")
        .arg(dir.join("value.o"))
        .status()
        .unwrap()
        .success());
    assert!(Command::new(archiver)
        .arg("rcs")
        .arg(dir.join("libprobe.a"))
        .arg(dir.join("value.o"))
        .status()
        .unwrap()
        .success());
    println!("cargo::metadata=INCLUDE={}", dir.display());
    println!("cargo:HEADER={}/value.h", dir.display());
    println!("cargo::metadata=FIRST=end\\");
    println!("cargo::metadata=SECOND=end\\\\");
    println!("cargo::metadata=LAST=sentinel");
    println!("cargo:rustc-env=HEADER={}/value.h", dir.display());
    println!("cargo:rustc-env=LITERAL=${{input_0}}=manual/bazel-out/example");
    println!("cargo:rustc-flags=-L{}", dir.display());
    println!("cargo:rustc-link-search=native={}", dir.display());
    println!("cargo:rustc-link-lib=static=probe");
}
