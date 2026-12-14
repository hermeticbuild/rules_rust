fn main() {
    assert_eq!(include_str!(env!("HEADER")), "own");
    println!("own");
}
