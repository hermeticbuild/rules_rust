# Validate recorded execution, not just target success. Feed one execution log per step.
def statuses:
    if .targetLabel == "//audit:both" then ["bazel-out/stable-status.txt", "bazel-out/volatile-status.txt"]
    elif .targetLabel == "//audit:plain" then []
    elif .mnemonic == "RustStampEnv" then ["bazel-out/stable-status.txt"]
    else ["bazel-out/volatile-status.txt"] end;
def roots:
    if .mnemonic == "StatusPair" then .commandArgs[-5]
    elif .mnemonic == "RustStampEnv" then .commandArgs[.commandArgs | index("--output") + 1]
    else [.commandArgs[] | select(startswith("--out-dir="))][0] end | split("/")[1];
def expected:
    ["//audit:stamped/Rustc", "//audit:stamped_lib/Rustc", "//audit:stamped_lib/RustcMetadata"] as $compiles |
    ["//audit:stamped/RustStampEnv", "//audit:stamped_lib/RustStampEnv", "//audit:both/StatusPair"] as $writers |
    if $step == "First" then $writers + $compiles + ["//audit:plain/Rustc", "//audit:plain/RustcMetadata"]
    elif $step == "Used" then $writers + $compiles
    elif $step == "Ignored" then $writers
    elif $step == "Volatile" then []
    elif $step == "Source" then $compiles
    else error($step) end | sort;
map(select(.targetLabel | startswith("//audit:"))) | sort_by(.targetLabel, .mnemonic) |
if map(.targetLabel + "/" + .mnemonic) != expected then error("unexpected actions in " + $step) else . end |
.[] |
.actualOutputs[0] as $output |
($output.path | split("/")[1]) as $original |
if (.runner != "darwin-sandbox"
    or ($output.digest.hash | length) != 64
    or ([.inputs[].path | select(endswith("-status.txt"))] | sort) != statuses
    or ([.commandArgs[] | select(endswith("-status.txt"))] | sort) != statuses
    or $original == "cfg"
    or roots != (if $mode == "strip" and ($server == "fixed" or
            ($server == "scope" and .targetLabel == "//audit:plain")) then "cfg" else $original end))
then error("check " + .targetLabel + "/" + .mnemonic + " in " + $step) else
    [$v,$server,$mode,$step,.targetLabel,.mnemonic,.runner,$original,roots,(statuses | join(",")),.digest.hash,$output.digest.hash] | @tsv
end
