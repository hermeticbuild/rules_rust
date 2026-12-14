include!(concat!(env!("OUT_DIR"), "/constant.rs"));
extern "C" {
    fn reader_value() -> i32;
}
fn main() {
    assert_eq!(carrier::HEADER, format!("#define PROBE {HEADER}\n"));
    assert_eq!(carrier::LITERAL, "${input_0}=manual/bazel-out/example");
    assert_eq!(unsafe { reader_value() }, 7);
    println!("{} {}", HEADER, carrier::value());
}
