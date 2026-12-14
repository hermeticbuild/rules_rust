fn main() {
    assert_eq!(env!("TOKEN"), "${input_0}=manual/bazel-out/example");
    assert_eq!(include_str!(env!("PATH_AGAIN")), "original");
    println!("original");
}
