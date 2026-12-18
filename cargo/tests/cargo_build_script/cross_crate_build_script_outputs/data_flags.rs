// Both the compiler and its native library search must find the same archive.
const _: &[u8] = include_bytes!(env!("ARCHIVE"));
