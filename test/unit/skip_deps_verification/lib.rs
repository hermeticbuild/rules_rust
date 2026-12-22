pub fn combined() -> i32 {
    dep::value() + my_macro::answer!()
}
