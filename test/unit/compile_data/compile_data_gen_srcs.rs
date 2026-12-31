pub mod generated;

/// Data loaded from compile data
pub const COMPILE_DATA: &str = include_str!("compile_data.txt");
pub const DECLARED_DATA: &str = include_str!(env!("COMPILE_DATA_PATH"));

#[cfg(test)]
mod test {
    use super::*;

    #[test]
    fn test_compile_data_contents() {
        assert_eq!(COMPILE_DATA.trim_end(), "compile data contents");
        assert_eq!(COMPILE_DATA, DECLARED_DATA);
    }

    #[test]
    fn test_generated_src() {
        assert_eq!(generated::GENERATED, "generated");
    }
}
