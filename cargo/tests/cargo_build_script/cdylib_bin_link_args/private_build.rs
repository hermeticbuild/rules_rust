// Export only the scalar read from a generated file.
fn main() {
    let value = std::fs::read_to_string(std::env::var("INPUT").unwrap()).unwrap();
    println!("cargo::rustc-env=ANSWER={}", value.trim());
}
