pub fn value() -> u8 {
    if cfg!(feature = "host") {
        29
    } else {
        41
    }
}
