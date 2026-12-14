fn main() {
    carrier::link();
    assert_eq!(include_str!(env!("FORWARDED")), "target bytes");
    println!("forwarded");
}
