fn main() {
    let runfiles = runfiles::Runfiles::create().unwrap();
    let marker = runfiles.rlocation(env!("MARKER")).unwrap();
    print!("{}", std::fs::read_to_string(marker).unwrap());
}
