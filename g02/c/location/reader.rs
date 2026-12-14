#[cfg(not(read_settings))]
compile_error!("Missing settings.args");

// Check the expansion at compile time. The wrapper must reject any binary
// retaining the sandbox's absolute path.
const _: () = {
    let actual = env!("EMBEDDED").as_bytes();
    let expected = concat!("prefix[", env!("ASSET"), "]%").as_bytes();
    assert!(actual.len() == expected.len());
    let mut i = 0;
    while i < actual.len() {
        assert!(actual[i] == expected[i]);
        i += 1;
    }
};

fn main() {
    let bytes = include_bytes!(env!("ASSET"));
    assert_eq!(bytes, b"blue");
    assert_eq!(env!("WINNER"), "overridden");
    assert_eq!(env!("LITERAL"), "${input_0} manual/bazel-out/example");
    println!("read settings, blue, override and literal");
}
