//! Tests transitive dependencies.

use std::collections::BTreeSet;

use c_proto::a::b::c::C;

#[test]
fn test_c() {
    let c = C {
        name: "c".to_string(),
    };

    // This shows that PartialOrd and Ord are implemented for C
    let set = BTreeSet::from([c]);
    assert_eq!(set.len(), 1, "{:#?}", set);
}
