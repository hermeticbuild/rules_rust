#[path = "lib.rs"]
mod original;

#[test]
fn production_source_location() {
    assert_eq!(library::LOCATION, original::LOCATION);
}
