fn main() {
    assert_eq!(std::env::var("KEEP").unwrap(), "foo\nbar");
    assert_eq!(std::env::var("TOKEN").unwrap(), "${out_dir}");
}
