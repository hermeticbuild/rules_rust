//! Shared by both diagnostic readers. Public env files keep their original bytes.
use std::fs::read_to_string;

pub fn read(spec: &str, kind: &str) -> Result<Option<Vec<String>>, String> {
    let mut parts = spec.split('\n');
    let path = parts.next().unwrap();
    let Some(table) = parts.next() else {
        return Ok(None);
    };
    let roots: Vec<_> = parts.collect();
    let contents = read_to_string(table).map_err(|e| e.to_string())?;
    let mut records = contents.lines();
    if records.next() != Some("G03B") {
        return Ok(None);
    }

    // Both generated writers add one backslash to a value ending in backslashes.
    // Supplied files never enter here. Keep their respective continuation grammars.
    let mut lines: Vec<_> = read_to_string(path)
        .map_err(|e| e.to_string())?
        .lines()
        .map(|line| line.strip_suffix('\\').unwrap_or(line).to_owned())
        .collect();
    for row in records {
        let fields: Vec<_> = row.splitn(4, '\t').collect();
        let [file, index, input, child] = fields[..] else {
            return Err("invalid Cargo record".into());
        };
        if file != kind {
            continue;
        }
        let index = index.parse::<usize>().map_err(|_| "bad index")?;
        let slot = input.parse::<usize>().map_err(|_| "bad slot")?;
        let root = roots.get(slot).ok_or("missing Cargo input")?;
        let line = lines.get_mut(index).ok_or("missing Cargo record")?;
        let (key, _) = line.split_once('=').ok_or("missing Cargo key")?;
        let slash = if child.is_empty() { "" } else { "/" };
        *line = format!("{key}=${{pwd}}/{root}{slash}{child}");
    }
    Ok(Some(lines))
}
