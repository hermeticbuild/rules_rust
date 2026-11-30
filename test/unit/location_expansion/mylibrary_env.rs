// Verify that rustc_env points to a generated file that rustc can read.
pub const MY_DATA: &[u8] = include_bytes!(env!("MY_DATA"));
