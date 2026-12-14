fn main() {
    let v = (left::value(), right::value());
    assert_eq!(v, (11, 22));
    println!("{} {}", v.0, v.1);
}
