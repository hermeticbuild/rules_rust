use std::collections::HashSet;
use std::ops::Range;

use proc_macro2::{TokenStream, TokenTree};
use syn::punctuated::Punctuated;
use syn::spanned::Spanned;
use syn::visit::{self, Visit};
use syn::{Meta, Token};

pub fn normalize(source: &str) -> syn::Result<Vec<u8>> {
    let tokens = source.parse::<TokenStream>()?;
    let file = syn::parse2::<syn::File>(tokens.clone())?;
    let mut production = Production {
        output: source.as_bytes().to_vec(),
        macros: HashSet::new(),
    };
    if file.attrs.iter().any(|attr| disables(&attr.meta)) {
        // Keep the inner cfg so rustc still excludes the module itself.
        for item in &file.items {
            production.blank(item.span().byte_range());
        }
    } else {
        production.visit_file(&file);
    }
    production.comments(tokens, 0..source.len());
    Ok(production.output)
}

struct Production {
    output: Vec<u8>,
    macros: HashSet<Range<usize>>,
}

impl Production {
    fn blank(&mut self, range: Range<usize>) {
        let bytes = &mut self.output[range];
        // One space per UTF-8 byte would move subsequent Unicode columns.
        if bytes.is_ascii() {
            for byte in bytes {
                if !matches!(*byte, b'\n' | b'\r' | b'\t') {
                    *byte = b' ';
                }
            }
        }
    }

    // Ordinary comments are gaps between tokens. Doc comments produce
    // several tokens with the same span, so skip overlapping spans.
    fn comments(&mut self, tokens: TokenStream, range: Range<usize>) {
        let mut cursor = range.start;
        for token in tokens {
            let span = token.span().byte_range();
            if span.start < cursor {
                continue;
            }
            self.blank(cursor..span.start);
            if let TokenTree::Group(group) = token
                && !self.macros.contains(&span)
            {
                self.comments(
                    group.stream(),
                    group.span_open().byte_range().end..group.span_close().byte_range().start,
                );
            }
            cursor = span.end;
        }
        self.blank(cursor..range.end);
    }
}

// A three-valued evaluation avoids assuming anything about target/features.
fn predicate(meta: &Meta) -> Option<bool> {
    match meta {
        Meta::Path(path) if path.is_ident("test") => Some(false),
        Meta::List(list) => {
            let args = list
                .parse_args_with(Punctuated::<Meta, Token![,]>::parse_terminated)
                .ok()?;
            if list.path.is_ident("not") && args.len() == 1 {
                predicate(&args[0]).map(|value| !value)
            } else if list.path.is_ident("all") || list.path.is_ident("any") {
                let all = list.path.is_ident("all");
                let mut result = Some(all);
                for arg in args {
                    match predicate(&arg) {
                        Some(value) if value != all => return Some(!all),
                        None => result = None,
                        _ => {}
                    }
                }
                result
            } else {
                None
            }
        }
        _ => None,
    }
}

fn disables(meta: &Meta) -> bool {
    let Meta::List(list) = meta else { return false };
    if list.path.is_ident("cfg") {
        list.parse_args::<Meta>().ok().as_ref().and_then(predicate) == Some(false)
    } else if list.path.is_ident("cfg_attr") {
        let Ok(args) = list.parse_args_with(Punctuated::<Meta, Token![,]>::parse_terminated) else {
            return false;
        };
        args.first().and_then(predicate) == Some(true) && args.iter().skip(1).any(disables)
    } else {
        false
    }
}

// Visit only nodes that can be removed without changing surrounding punctuation.
macro_rules! visit_items {
    ($($method:ident: $ty:ident),* $(,)?) => {$(
        fn $method(&mut self, item: &'ast syn::$ty) {
            if item.attrs.iter().any(|attr| disables(&attr.meta)) {
                self.blank(item.span().byte_range());
            } else {
                visit::$method(self, item);
            }
        }
    )*};
}

impl<'ast> Visit<'ast> for Production {
    fn visit_macro(&mut self, mac: &'ast syn::Macro) {
        self.macros.insert(mac.delimiter.span().join().byte_range());
    }

    fn visit_item_fn(&mut self, item: &'ast syn::ItemFn) {
        if item
            .attrs
            .iter()
            .any(|attr| attr.path().is_ident("test") || disables(&attr.meta))
        {
            self.blank(item.span().byte_range());
        } else {
            visit::visit_item_fn(self, item);
        }
    }

    visit_items! {
        visit_item_const: ItemConst,
        visit_item_enum: ItemEnum,
        visit_item_extern_crate: ItemExternCrate,
        visit_item_foreign_mod: ItemForeignMod,
        visit_item_impl: ItemImpl,
        visit_item_macro: ItemMacro,
        visit_item_mod: ItemMod,
        visit_item_static: ItemStatic,
        visit_item_struct: ItemStruct,
        visit_item_trait: ItemTrait,
        visit_item_trait_alias: ItemTraitAlias,
        visit_item_type: ItemType,
        visit_item_union: ItemUnion,
        visit_item_use: ItemUse,
        visit_local: Local,
        visit_stmt_macro: StmtMacro,
        visit_impl_item_const: ImplItemConst,
        visit_impl_item_fn: ImplItemFn,
        visit_impl_item_type: ImplItemType,
        visit_impl_item_macro: ImplItemMacro,
        visit_trait_item_const: TraitItemConst,
        visit_trait_item_fn: TraitItemFn,
        visit_trait_item_type: TraitItemType,
        visit_trait_item_macro: TraitItemMacro,
        visit_foreign_item_fn: ForeignItemFn,
        visit_foreign_item_static: ForeignItemStatic,
        visit_foreign_item_type: ForeignItemType,
        visit_foreign_item_macro: ForeignItemMacro,
    }
}

#[cfg(test)]
mod tests {
    use super::normalize;

    #[test]
    fn blank_only_comments_and_test_items() {
        let source = "#[cfg(test)] mod t {}\r\n/// docs\r\n\tfn f() { /*x*/ m!(/*y*/); }";
        let expected = b"                     \r\n/// docs\r\n\tfn f() {       m!(/*y*/); }";
        assert_eq!(normalize(source).unwrap(), expected);
    }

    #[test]
    fn keep_unknown_cfg_predicates() {
        let source = r#"#[cfg(any(test, unix))] fn a() {}
#[cfg(all(test, unix))] fn b() {}
#[cfg_attr(not(test), cfg(test))] fn c() {}
#[test] fn d() {}"#;
        assert_eq!(
            normalize(source).unwrap().trim_ascii_end(),
            b"#[cfg(any(test, unix))] fn a() {}"
        );
    }
}
