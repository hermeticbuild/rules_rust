// Verify that rust_test expands rustc_env before compiling the test.
const _MY_DATA: &[u8] = include_bytes!(env!("MY_DATA"));
