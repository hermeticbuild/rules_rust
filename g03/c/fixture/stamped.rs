fn main() {
    assert_eq!(env!("VALUE"), stamped_lib::value());
    println!("{}", env!("VALUE"));
}
