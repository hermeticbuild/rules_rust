#[cfg(test)]
mod tests {}

pub const LOCATION: (&str, u32, u32) = (file!(), line!(), /* here */ column!());
