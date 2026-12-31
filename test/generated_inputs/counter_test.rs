#[test]
fn configured_crates_have_independent_statics() {
    assert_eq!((counter::next(), other_counter::next()), (0, 0));
}
