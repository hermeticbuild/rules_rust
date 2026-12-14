extern "C" {
    fn native_value() -> i32;
}
pub fn value() -> i32 {
    unsafe { native_value() }
}
pub const HEADER: &str = include_str!(env!("HEADER"));
pub const LITERAL: &str = env!("LITERAL");
