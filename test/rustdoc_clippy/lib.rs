/// Trims leading and trailing whitespace.
///
/// ```
/// assert_eq!(rustdoc_clippy_fixture::trim(" greeting "), "greeting");
/// ```
///
/// This snippet only fails to compile when Clippy checks the example against
/// the crate's lint file.
///
/// ```compile_fail
/// println!("this violates clippy::print_stdout");
/// ```
pub fn trim(input: &str) -> &str {
    input.trim()
}
