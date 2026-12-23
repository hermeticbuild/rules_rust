#[test]
pub fn test_data_rootpath() {
    assert_eq!(
        "cargo/tests/cargo_build_script/location_expansion/target_data.txt",
        env!("DATA_ROOTPATH")
    );
}

#[test]
pub fn test_tool_rootpath() {
    assert_eq!(
        "cargo/tests/cargo_build_script/location_expansion/exec_data.txt",
        env!("TOOL_ROOTPATH")
    );
}

#[test]
pub fn test_execpath() {
    // This is a standalone generated file. Rustc must still be able to open it.
    assert_eq!(include_str!(env!("DATA_FILE")), "target");
    assert_eq!(env!("DATA_CONFIG"), "target");
    assert_eq!(env!("TOOL_CONFIG"), "exec");
}
