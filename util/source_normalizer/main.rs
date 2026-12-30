mod normalize;

use anyhow::{Context, Result, bail, ensure};
use std::{
    collections::HashMap,
    env, fs,
    path::{Component, Path},
};

fn main() -> Result<()> {
    let params = env::args_os().nth(1).context("expected parameter file")?;
    let args = fs::read_to_string(&params).with_context(|| format!("reading {params:?}"))?;
    let mut args = args.lines();
    let output = Path::new(args.next().context("missing output directory")?);
    let mut sources = HashMap::new();
    while let Some(mode) = args.next() {
        let input = Path::new(args.next().context("missing input")?);
        let relative = Path::new(args.next().context("missing relative path")?);
        let normalize = match mode {
            "copy" => false,
            "normalize" => true,
            _ => bail!("unknown input mode {mode:?}"),
        };
        ensure!(
            relative
                .components()
                .all(|c| matches!(c, Component::Normal(_) | Component::CurDir)),
            "expected a path within the output directory: {relative:?}"
        );
        if let Some(previous) = sources.insert(relative, input) {
            ensure!(
                previous == input,
                "conflicting inputs {previous:?} and {input:?} for {relative:?}"
            );
            // Sources precede compile_data, which can include the same file.
            continue;
        }
        let dest = output.join(relative);
        fs::create_dir_all(dest.parent().context("output has no parent")?)?;
        if normalize && input.extension().is_some_and(|ext| ext == "rs") {
            let source = fs::read_to_string(input).with_context(|| format!("reading {input:?}"))?;
            // Leave fragments and syntax unknown to syn for rustc to interpret.
            fs::write(dest, normalize::normalize(&source).unwrap_or(source))?;
        } else {
            fs::copy(input, dest)?;
        }
    }
    Ok(())
}
