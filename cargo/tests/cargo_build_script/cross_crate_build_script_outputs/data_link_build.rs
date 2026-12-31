fn main() {
    let dir = std::env::var("NATIVE_DIR").unwrap();
    println!("cargo::rustc-link-search=native={dir}");
    println!("cargo::rustc-link-lib=static=cross_crate_lib");
}
