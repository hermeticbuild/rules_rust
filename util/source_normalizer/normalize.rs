use proc_macro2::{TokenStream, TokenTree};
use syn::spanned::Spanned;
use syn::visit::{self, Visit};

pub fn normalize(source: &str) -> syn::Result<String> {
    let source = source.strip_prefix('\u{feff}').unwrap_or(source);
    let tokens = source.parse::<TokenStream>()?;
    let file = syn::parse2::<syn::File>(tokens.clone())?;
    let mut mask = SourceMask {
        keep: vec![false; source.len()],
    };
    mask.keep_tokens(tokens);
    if cfg_test(&file.attrs) {
        // Leave the inner cfg in place so rustc still excludes this module.
        for item in &file.items {
            mask.keep[item.span().byte_range()].fill(false);
        }
    } else {
        mask.visit_file(&file);
    }

    // Drop comments through the end of the line. Before another token on
    // the same line, keep its column by padding once per Unicode character.
    let mut output = String::with_capacity(source.len());
    let mut end = 0;
    for (i, ch) in source.char_indices() {
        if matches!(ch, '\n' | '\r') {
            output.truncate(end);
        } else if !mask.keep[i] {
            output.push(if ch == '\t' { ch } else { ' ' });
            continue;
        }
        output.push(ch);
        end = output.len();
    }
    output.truncate(end);
    Ok(output)
}

struct SourceMask {
    keep: Vec<bool>,
}

impl SourceMask {
    // Ordinary comments have no tokens. Doc comments do.
    fn keep_tokens(&mut self, tokens: TokenStream) {
        for token in tokens {
            if let TokenTree::Group(group) = token {
                self.keep[group.span_open().byte_range()].fill(true);
                self.keep_tokens(group.stream());
                self.keep[group.span_close().byte_range()].fill(true);
            } else {
                self.keep[token.span().byte_range()].fill(true);
            }
        }
    }
}

fn cfg_test(attrs: &[syn::Attribute]) -> bool {
    attrs.iter().any(|attr| {
        attr.path().is_ident("cfg") && attr.parse_args::<syn::Ident>().is_ok_and(|id| id == "test")
    })
}

impl<'ast> Visit<'ast> for SourceMask {
    fn visit_macro(&mut self, mac: &'ast syn::Macro) {
        self.keep[mac.delimiter.span().join().byte_range()].fill(true);
    }

    fn visit_item(&mut self, item: &'ast syn::Item) {
        let test_only = match item {
            syn::Item::Mod(m) => cfg_test(&m.attrs),
            syn::Item::Fn(f) => {
                cfg_test(&f.attrs) || f.attrs.iter().any(|a| a.path().is_ident("test"))
            }
            _ => false,
        };
        if test_only {
            self.keep[item.span().byte_range()].fill(false);
        } else {
            visit::visit_item(self, item);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::normalize;

    #[test]
    fn drop_comments_at_line_end_and_eof() {
        for source in [
            "// café\r\nfn f() {} /* long\n   comment */\n// no final newline",
            "// x\r\nfn f() {} /* a\nb */\n// y",
        ] {
            assert_eq!(normalize(source).unwrap(), "\r\nfn f() {}\n\n");
        }
    }

    #[test]
    fn keep_production_tokens_and_columns() {
        let source = r#"#[cfg(test)] mod t {}
#[test] fn t() {}
/// docs
#[cfg(any(test, unix))]
fn f() { /*é*/ m!(/*y*/); }"#;
        let expected = r#"

/// docs
#[cfg(any(test, unix))]
fn f() {       m!(/*y*/); }"#;
        assert_eq!(normalize(source).unwrap(), expected);
    }
}
