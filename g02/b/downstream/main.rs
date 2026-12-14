fn main() {
    let text = manifest_path_probe::manifest_contents();
    assert!(text.contains("name = \"manifest_path_probe\""));
    println!("confirmed manifest_path_probe");
}
