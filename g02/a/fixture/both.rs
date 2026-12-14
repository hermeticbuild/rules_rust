fn main() {
    let (host, data) = expand::read!();
    println!("{} {} {}", common::value(), host, data);
}
