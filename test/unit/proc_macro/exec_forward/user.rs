/// ```
/// assert_eq!(user::answer(), 42);
/// ```
pub fn answer() -> u32 {
    answer_macro::answer!() + plain::plain()
}
