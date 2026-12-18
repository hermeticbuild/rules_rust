extern "C" {
    fn native_dep() -> i32;
}

fn main() {
    println!("{}", unsafe { native_dep() });
}
