#[test]
fn test_combined() {
    assert_eq!(dep::value(), my_macro::answer!());
}
