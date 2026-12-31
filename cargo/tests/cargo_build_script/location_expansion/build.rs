fn execpath(name: &str, rootpath: &str) -> String {
    let path = std::env::var(name).expect("Environment variable not set");
    assert!(std::path::Path::new(&path).is_absolute());
    assert!(std::path::Path::new(&path).ends_with(std::env::var(rootpath).unwrap()));
    path
}

fn main() {
    let data = execpath("DATA_EXECPATH", "DATA_ROOTPATH");
    let tool = execpath("TOOL_EXECPATH", "TOOL_ROOTPATH");
    println!("cargo:rustc-env=DATA_FILE={data}");
    assert!(std::env::var("CFLAGS")
        .unwrap()
        .ends_with(&format!("-I{} -DVALUE=100%s={}", data, tool)));
    println!(
        "cargo:rustc-env=DATA_ROOTPATH={}",
        std::env::var("DATA_ROOTPATH").expect("Environment variable not set")
    );
    println!(
        "cargo:rustc-env=DATA_CONFIG={}",
        std::fs::read_to_string(data).unwrap()
    );
    println!(
        "cargo:rustc-env=TOOL_ROOTPATH={}",
        std::env::var("TOOL_ROOTPATH").expect("Environment variable not set")
    );
    println!(
        "cargo:rustc-env=TOOL_CONFIG={}",
        std::fs::read_to_string(tool).unwrap()
    );
}
