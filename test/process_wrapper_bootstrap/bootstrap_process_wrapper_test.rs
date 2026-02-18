//! Tests for the bootstrap process wrapper.

use std::env;
use std::process::Command;

use runfiles::Runfiles;

fn resolve_runfile(env_var: &str) -> String {
    let rfiles = Runfiles::create().unwrap();
    let rlocationpath = env::var(env_var).unwrap();
    runfiles::rlocation!(rfiles, rlocationpath.as_str())
        .unwrap()
        .display()
        .to_string()
}

#[test]
fn test_substitutes_pwd() {
    let wrapper = resolve_runfile("BOOTSTRAP_PROCESS_WRAPPER_RLOCATIONPATH");
    let probe = resolve_runfile("BOOTSTRAP_PROCESS_WRAPPER_PROBE_RLOCATIONPATH");
    let pwd = env::current_dir().unwrap().display().to_string();

    let output = Command::new(wrapper)
        .arg("--")
        .arg(probe)
        .arg("${pwd}/suffix")
        .output()
        .unwrap();

    assert!(
        output.status.success(),
        "wrapper failed: status={:?}, stderr={}",
        output.status,
        String::from_utf8_lossy(&output.stderr),
    );

    let stdout = String::from_utf8(output.stdout).unwrap();
    assert_eq!(stdout.trim_end(), format!("{}/suffix", pwd));
}

#[test]
fn test_propagates_exit_code() {
    let wrapper = resolve_runfile("BOOTSTRAP_PROCESS_WRAPPER_RLOCATIONPATH");
    let probe = resolve_runfile("BOOTSTRAP_PROCESS_WRAPPER_PROBE_RLOCATIONPATH");

    let status = Command::new(wrapper)
        .arg("--")
        .arg(probe)
        .env("BOOTSTRAP_PROCESS_WRAPPER_PROBE_EXIT_CODE", "23")
        .status()
        .unwrap();

    assert_eq!(status.code(), Some(23));
}

/// Test that the shell process wrapper replaces `${pwd}` in environment
/// variables and in arguments. The real process wrapper does both.
#[cfg(unix)]
#[test]
fn test_expands_pwd_in_env() {
    use std::process::Command;

    // The wrapper replaces `${pwd}` with the physical working directory.
    let pwd = std::env::current_dir().unwrap().canonicalize().unwrap();
    let pwd = pwd.to_str().unwrap();

    let output = Command::new("/bin/sh")
        .arg(process_wrapper_script())
        .args(["--", "/bin/sh", "-c"])
        .arg(r#"printf '%s\n%s\n%s\n' "$EXPANDED" "$UNCHANGED" "$1""#)
        .args(["sh", "${pwd}/arg"])
        .env("EXPANDED", "${pwd}/env")
        .env("UNCHANGED", "no placeholder")
        .output()
        .unwrap();

    assert!(
        output.status.success(),
        "process_wrapper.sh failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8(output.stdout).unwrap(),
        format!("{pwd}/env\nno placeholder\n{pwd}/arg\n")
    );
}

/// Test that the batch process wrapper replaces `${pwd}` in environment
/// variables and in arguments. The real process wrapper does both.
///
/// The child command is `cmd /C set <prefix>`, which prints every variable
/// with that prefix from the child's own environment. This avoids `%VAR%`
/// expansions in the arguments, which cmd would expand too early.
#[cfg(windows)]
#[test]
fn test_expands_pwd_in_env() {
    use std::process::Command;

    // The wrapper replaces `${pwd}` with `%CD%`.
    let pwd = std::env::current_dir().unwrap();
    let pwd = pwd.to_str().unwrap();

    // Run through `cmd /C` so the arguments reach the batch file verbatim.
    // When a `.bat` is the program, `Command` quotes arguments that contain
    // `{}` and the quotes would then show up in the output of `echo`.
    let run = |args: &[&str]| {
        let output = Command::new("cmd")
            .arg("/C")
            .arg(process_wrapper_batch())
            .arg("--")
            .args(args)
            .env("RULES_RUST_TEST_EXPANDED", "${pwd}\\env")
            .env("RULES_RUST_TEST_UNCHANGED", "no placeholder")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "process_wrapper.bat failed: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        let stdout = String::from_utf8(output.stdout).unwrap();
        stdout
            .lines()
            .map(|line| line.trim_end().to_owned())
            .collect::<Vec<_>>()
    };

    assert_eq!(
        run(&["cmd", "/C", "set", "RULES_RUST_TEST_"]),
        vec![
            format!("RULES_RUST_TEST_EXPANDED={pwd}\\env"),
            "RULES_RUST_TEST_UNCHANGED=no placeholder".to_owned(),
        ]
    );
    assert_eq!(
        run(&["cmd", "/C", "echo", "${pwd}\\arg"]),
        vec![format!("{pwd}\\arg")]
    );
}
