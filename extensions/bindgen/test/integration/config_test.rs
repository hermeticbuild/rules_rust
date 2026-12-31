//! A generated header named by a public C++ define must be visible to bindgen.

#[test]
fn reads_generated_config() {
    assert_eq!(config_bindgen::CONFIG_VALUE, 42);
}
