use proc_macro::TokenStream;

#[proc_macro]
pub fn answer(_: TokenStream) -> TokenStream {
    let path = std::path::Path::new(helper::PATH).with_file_name("answer.txt");
    std::fs::read_to_string(&path)
        .unwrap_or_else(|e| panic!("reading {path:?}: {e}"))
        .parse()
        .unwrap()
}
