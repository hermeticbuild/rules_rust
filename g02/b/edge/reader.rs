fn main() {
    let path = std::env::var("DEP_EDGE_HEADER").unwrap();
    let token = std::env::var("DEP_EDGE_TOKEN").unwrap();
    let dir = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{dir}/value.h"), "decoy").unwrap();
    assert_eq!(std::fs::read_to_string(&path).unwrap(), "target bytes");
    std::fs::write(format!("{dir}/token"), token).unwrap();
    println!("cargo:rustc-env=FORWARDED={path}");
}
