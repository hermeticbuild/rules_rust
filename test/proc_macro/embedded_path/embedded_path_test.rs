#[test]
fn reads_generated_file() {
    assert_eq!(reader::ANSWER, 42);
    assert_eq!(facade::answer!(), 42);
}
