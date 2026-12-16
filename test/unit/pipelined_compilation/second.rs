use first::first_fun;
use my_macro::noop;

#[noop]
pub fn fun() -> u8 {
    first_fun()
}
