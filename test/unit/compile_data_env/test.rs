#[test]
fn reads_generated_compile_data() {
    assert_eq!(include_str!(env!("GENERATED_PATH")).trim(), "hello");
}
