#[cfg(test)]
mod tests {
    #[test]
    fn production_source_location() {
        assert_eq!(library::LOCATION, super::LOCATION);
    }
}

pub const LOCATION: (&str, u32, u32) = (file!(), line!(), /* café */ column!());
