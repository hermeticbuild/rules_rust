fn main() {
    let get = |key| std::env::var(key).unwrap();
    assert_eq!(get("DEP_ORIGINAL_TOKEN"), "${out_dir}");
    assert_eq!(
        get("DEP_ORIGINAL_OTHER"),
        "${input_0}=manual/bazel-out/example"
    );
    assert_eq!(get("DEP_ORIGINAL_ONE"), "end\\");
    assert_eq!(get("DEP_ORIGINAL_TWO"), "end\\\\");
    assert_eq!(get("DEP_ORIGINAL_LAST"), "sentinel");
    let path = get("DEP_ORIGINAL_HEADER");
    assert_eq!(std::fs::read_to_string(&path).unwrap(), "original");
    std::fs::write(format!("{}/key=42.h", get("OUT_DIR")), "decoy").unwrap();
    println!("cargo::metadata=AGAIN={path}");
}
