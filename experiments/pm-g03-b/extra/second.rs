fn main() {
    let path = std::env::var("DEP_NEXT_AGAIN").unwrap();
    assert_eq!(std::fs::read_to_string(&path).unwrap(), "original");
    println!("cargo:rustc-env=TOKEN=${{input_0}}=manual/bazel-out/example");
    println!("cargo:rustc-env=PATH_AGAIN={path}");
}
