pub fn value() -> u8 {
    if cfg!(feature = "two") {
        22
    } else {
        11
    }
}
