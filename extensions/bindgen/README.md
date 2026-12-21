# Rust Bindgen Rules

These rules are for using [Bindgen][bindgen] to generate [Rust][rust] bindings to C (and some C++) libraries.

See the `rules_rust` documentation for more info: https://bazelbuild.github.io/rules_rust/rust_bindgen.html

[rust]: http://www.rust-lang.org/
[bindgen]: https://github.com/rust-lang/rust-bindgen

## Path mapping with static function wrappers

With `wrap_static_fns = True`, bindgen writes the input header path into the
generated C file. If you also enable path mapping for C++ compilation, use a
checked-in header that includes any generated header by its public include
name. Pass that checked-in header to bindgen and declare both through `cc_lib`.
