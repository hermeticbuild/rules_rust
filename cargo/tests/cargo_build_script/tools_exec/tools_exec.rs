#[test]
pub fn test_tool_exec() {
    assert_eq!(env!("TOOL_CONFIG"), "exec");
}
