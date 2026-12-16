extern crate native_only_rust;

unsafe extern "C" {
    fn native_first() -> i32;
    fn native_second() -> i32;
    fn native_odd() -> i32;
}

#[link(name = "named_archive")]
unsafe extern "C" {
    fn native_named() -> i32;
}

/// Calls four native archives and a Rust dependency also called by native code.
///
/// ```
/// assert_eq!(native_api::sum(), 42);
/// ```
pub fn sum() -> i32 {
    unsafe {
        native_first()
            + native_second()
            + native_odd()
            + native_named()
            + rust_leaf::rust_from_native()
    }
}
