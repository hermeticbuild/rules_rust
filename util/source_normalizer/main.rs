mod normalize;

use std::{
    collections::HashMap,
    env,
    error::Error,
    fs,
    path::{Component, Path},
};

fn main() -> Result<(), Box<dyn Error>> {
    let params = env::args_os().nth(1).ok_or("expected parameter file")?;
    let args = fs::read_to_string(&params).map_err(|e| format!("{params:?}: {e}"))?;
    let mut args = args.lines();
    let output = Path::new(args.next().ok_or("missing output directory")?);
    let mut sources = HashMap::new();
    while let Some(mode) = args.next() {
        let input = Path::new(args.next().ok_or("missing input")?);
        let relative = Path::new(args.next().ok_or("missing relative path")?);
        if !relative
            .components()
            .all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
        {
            return Err(format!("invalid output path {relative:?}").into());
        }
        if let Some(previous) = sources.insert(relative, input) {
            if previous != input {
                return Err(format!("{relative:?} maps to both {previous:?} and {input:?}").into());
            }
            // Sources precede compile_data, which can include the same file.
            continue;
        }
        let dest = output.join(relative);
        fs::create_dir_all(dest.parent().ok_or("output has no parent")?)?;
        match mode {
            "normalize" if input.extension().is_some_and(|ext| ext == "rs") => {
                let source = fs::read_to_string(input).map_err(|e| format!("{input:?}: {e}"))?;
                // Leave fragments and syntax unknown to syn for rustc to interpret.
                fs::write(dest, normalize::normalize(&source).unwrap_or(source))?;
            }
            "copy" | "normalize" => {
                fs::copy(input, dest)?;
            }
            _ => return Err(format!("unknown input mode {mode:?}").into()),
        }
    }
    Ok(())
}
