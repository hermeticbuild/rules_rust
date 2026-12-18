fn main() {
    let archive = std::env::var("ARCHIVE")
        .or_else(|_| std::env::var("DEP_FILE_ARCHIVE"))
        .unwrap();
    println!("cargo::metadata=ARCHIVE={archive}");
    let dir = std::path::Path::new(&archive).parent().unwrap();
    println!("cargo:rustc-link-search=native={}", dir.display());
}
