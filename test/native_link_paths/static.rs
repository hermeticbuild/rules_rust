#[unsafe(no_mangle)]
pub extern "C" fn native_answer() -> i32 {
    native_api::sum()
}
