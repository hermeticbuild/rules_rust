fn main() {
    let path = format!("{}/self.h", std::env::var("OUT_DIR").unwrap());
    std::fs::write(&path, "own").unwrap();
    println!("cargo:rustc-env=HEADER={path}");
}
