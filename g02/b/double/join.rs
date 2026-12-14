fn main() {
    let read = |key| std::fs::read_to_string(std::env::var(key).unwrap()).unwrap();
    let one = read("DEP_ONE_HEADER");
    let two = read("DEP_TWO_HEADER");
    assert_eq!(one, "one");
    assert_eq!(two, "two");
    std::fs::write(
        format!("{}/joined", std::env::var("OUT_DIR").unwrap()),
        format!("{one} {two}"),
    )
    .unwrap();
}
