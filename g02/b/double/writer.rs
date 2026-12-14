fn main() {
    let dir = std::env::var("OUT_DIR").unwrap();
    let name = std::env::var("CARGO_MANIFEST_LINKS").unwrap();
    std::fs::write(format!("{dir}/value.h"), name).unwrap();
    println!("cargo::metadata=HEADER={dir}/value.h");
}
