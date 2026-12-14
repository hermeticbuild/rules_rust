extern crate proc_macro;

#[proc_macro]
pub fn read(_: proc_macro::TokenStream) -> proc_macro::TokenStream {
    // Diagnostic fixture. The consuming rustc's --extern identifies the host
    // directory even if its layout differs from the macro compilation.
    let library = std::env::args()
        .find_map(|s| {
            s.strip_prefix("--extern=expand=")
                .map(std::path::PathBuf::from)
        })
        .expect("inline --extern=expand");
    let asset = std::fs::read_to_string(library.with_file_name("number.txt")).unwrap();
    format!("({}, {})", common::value(), asset).parse().unwrap()
}
