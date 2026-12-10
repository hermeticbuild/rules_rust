mod normalize;

use anyhow::{Context, Result, bail, ensure};
use std::{
    collections::HashMap,
    env, fs,
    path::{Component, Path, PathBuf},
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
        stage(input, &output.join(relative), normalize, &mut sources)
            .with_context(|| format!("staging {input:?}"))?;
    }
    Ok(())
}

fn stage(
    input: &Path,
    output: &Path,
    normalize: bool,
    sources: &mut HashMap<PathBuf, PathBuf>,
) -> Result<()> {
    if input.is_dir() {
        fs::create_dir_all(output)?;
        for entry in fs::read_dir(input)? {
            let entry = entry?;
            stage(
                &entry.path(),
                &output.join(entry.file_name()),
                normalize,
                sources,
            )?;
        }
        return Ok(());
    }
    if let Some(previous) = sources.insert(output.to_owned(), input.to_owned()) {
        ensure!(
            previous == input,
            "conflicting sources {previous:?} and {input:?} for {output:?}"
        );
        // Sources precede compile_data, which can also include the same file.
        return Ok(());
    }
    fs::create_dir_all(output.parent().context("output has no parent")?)?;
    if normalize && input.extension().is_some_and(|ext| ext == "rs") {
        let source = fs::read_to_string(input)?;
        // Source globs can contain templates or Rust fragments. Leave files
        // syn cannot parse for rustc to interpret if they are actually used.
        let normalized = normalize::normalize(&source).unwrap_or_else(|_| source.into_bytes());
        fs::write(output, normalized)?;
    } else {
        fs::copy(input, output)?;
    }
    Ok(())
}
