fn main() {
    let archive = std::env::var("ARCHIVE").unwrap();
    let dir = std::path::Path::new(&archive).parent().unwrap();
    println!("cargo:rustc-link-search=native={}", dir.display());
}
