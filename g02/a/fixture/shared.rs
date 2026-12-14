#[no_mangle]
pub extern "C" fn answer() -> u8 {
    with_script::answer!()
}
