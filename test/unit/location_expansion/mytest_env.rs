// Expanding rust_test locations too early left a configured path in MY_DATA
// while the compiler saw the input under bazel-out/cfg (see #4117).
const _MY_DATA: &[u8] = include_bytes!(env!("MY_DATA"));
