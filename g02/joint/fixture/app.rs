fn main() {
    println!(
        "{} {} {} {}",
        carrier::value(),
        include_str!(env!("READER_MARKER")),
        expand::host_value!(),
        env!("STAMP")
    );
}
