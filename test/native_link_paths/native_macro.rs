extern crate proc_macro;

#[proc_macro]
pub fn native_answer(_: proc_macro::TokenStream) -> proc_macro::TokenStream {
    native_api::sum().to_string().parse().unwrap()
}
