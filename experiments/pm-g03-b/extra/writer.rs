fn main() {
    let dir = std::env::var("OUT_DIR").unwrap();
    let path = format!("{dir}/key=42.h");
    std::fs::write(&path, "original").unwrap();
    println!("cargo:HEADER={path}");
    println!("cargo::metadata=TOKEN=${{out_dir}}");
    println!("cargo::metadata=OTHER=${{input_0}}=manual/bazel-out/example");
    println!("cargo::metadata=ONE=end\\");
    println!("cargo::metadata=TWO=end\\\\");
    println!("cargo::metadata=LAST=sentinel");
}
