fn main() {
    assert_eq!(
        std::env::var("DEP_ORIGINAL_ONE").unwrap(),
        "end\\\nDEP_ORIGINAL_TWO=end\\\\\nDEP_ORIGINAL_LAST=sentinel"
    );
    assert!(std::env::var_os("DEP_ORIGINAL_TWO").is_none());
    assert!(std::env::var_os("DEP_ORIGINAL_LAST").is_none());
}
