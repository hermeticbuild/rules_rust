extern "C" {
    fn get_one() -> i32;
    fn get_two() -> i32;
    fn get_three() -> i32;
}

fn main() {
    unsafe {
        assert_eq!((get_one(), get_two(), get_three()), (1, 2, 3));
    }
}
