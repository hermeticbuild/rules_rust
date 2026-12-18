fn main() {
    let dir = std::env::var("NATIVE_DIR").unwrap();
    println!("cargo::rustc-env=ARCHIVE={dir}/libcross_crate_lib.a");
    println!("cargo::rustc-flags=-Lnative={dir}");
    println!("cargo::rustc-link-lib=static=cross_crate_lib");
}
