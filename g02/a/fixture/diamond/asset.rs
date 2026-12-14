pub fn value() -> u8 {
    include_str!("data.txt").parse().unwrap()
}
