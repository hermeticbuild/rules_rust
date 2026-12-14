use proc_macro::TokenStream;

#[proc_macro]
pub fn host_value(_: TokenStream) -> TokenStream {
    std::fs::read_to_string("host.txt")
        .unwrap()
        .parse()
        .unwrap()
}
