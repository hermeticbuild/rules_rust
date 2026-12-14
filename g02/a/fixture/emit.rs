fn main() {
    println!("cargo:rustc-cdylib-link-arg=-Wl,-G02_HOST_ONLY");
}
