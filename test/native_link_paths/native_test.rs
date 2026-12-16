#[test]
fn executable_and_proc_macro_link_native_archives() {
    assert_eq!(env!("RUSTC_BOOTSTRAP"), "1");
    assert_eq!(native_api::sum(), 42);
    assert_eq!(native_macro::native_answer!(), 42);
}
