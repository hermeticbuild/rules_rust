fn main() {
    assert_eq!(native_api::sum(), 42);
    assert_eq!(native_macro::native_answer!(), 42);
}
