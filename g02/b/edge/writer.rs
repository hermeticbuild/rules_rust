fn main() {
    let dir = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{dir}/value.h"), "target bytes").unwrap();
    println!("cargo::metadata=HEADER={dir}/value.h");
    println!("cargo::metadata=TOKEN=${{out_dir}}");
}
