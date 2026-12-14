pub fn value() -> u8 {
    include_str!("number.txt").parse().unwrap()
}
