fn main() {
    let archive = std::env::var("DEP_RELAY_ARCHIVE").unwrap();
    assert_eq!(std::fs::read(archive).unwrap(), b"!<arch>\n");
}
