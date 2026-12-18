use std::env;
use std::path::Path;

fn main() {
    // LD can also come from the Rust toolchain when no C toolchain is used.
    let tools: &[&str] = if env::var_os("CC").is_some() {
        &["CC", "CXX", "AR", "LD"]
    } else {
        &["LD"]
    };
    for key in tools {
        let path = env::var(key).unwrap();
        assert!(Path::new(&path).is_file(), "{} not found at {}", key, path);
    }
}
