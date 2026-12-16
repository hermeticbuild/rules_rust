#[cfg(not(all(test_execpath, test_execpaths, test_location, test_locations)))]
compile_error!("rustc must read all four response files");
