use std::env::var;
use std::path::PathBuf;

fn main() {
    // Mirrors sys-crates like libssh2-sys consuming libz-sys: the producer's
    // build script advertised `$OUT_DIR/include` via `cargo:include=`, which
    // must resolve to the producer's directory as staged for this action.
    let include = var("DEP_Z_INCLUDE").expect("DEP_Z_INCLUDE should be set");
    let header = PathBuf::from(&include).join("header.h");
    assert_eq!(
        std::fs::read_to_string(&header).unwrap(),
        "// generated\n",
        "unexpected header at {}",
        header.display()
    );
    println!("cargo:rustc-env=Z_HEADER={}", header.display());

    let headers = PathBuf::from(var("DEP_Z_HEADERS").unwrap());
    let contents = std::fs::read_to_string(headers.join("a_file")).unwrap();
    assert_eq!(contents.trim(), "content");
}

#[test]
fn read_forwarded_header() {
    assert_eq!(include_str!(env!("Z_HEADER")), "// generated\n");
}
