# jq -ner -f cache.jq "$root"/logs/*.json
def one($run; $name; $kind):
  [ .[] | select(.run == $run and .targetLabel == ("//:" + $name) and .mnemonic == $kind) ] |
  if length == 1 then .[0] else error("missing or duplicate " + $run + " " + $name + " " + $kind) end;
def mapped: any(.commandArgs[]; startswith("--out-dir=bazel-out/cfg/"));
def ran: .runner == "darwin-sandbox" and .cacheHit == false;
def hit: .runner == "disk cache hit" and .cacheHit;
def bytes: .actualOutputs[0].digest.hash;
def identity: [.digest.hash, bytes];
def require($ok; $message): if $ok then . else error($message) end;

[inputs | select(.targetLabel | startswith("//:")) | .run = (input_filename | split("/")[-1] | split(".")[0])] |
["strip", "off"][] as $mode |
("Resume-" + $mode) as $resumed |
(if $mode == "strip" then "Cold-strip" else "FreshOff" end) as $cold |
("Prime-" + $mode) as $prime |
require(all(.[]; .run != $prime or .targetLabel != "//:generated" or .mnemonic != "Rustc"); "prime did full codegen") |
[["generated", "RustcMetadata", true], ["middle", "Rustc", true], ["generated", "Rustc", false],
 ["staged", "Rustc", false], ["client", "Rustc", false]][] as $case |
$case[0] as $label | $case[1] as $kind |
one($resumed; $label; $kind) as $r |
one($cold; $label; $kind) as $c |
($mode + " " + $label + " " + $kind) as $desc |
require(($c | ran) and ($c | mapped) == ($mode == "strip") and ($c | identity) == ($r | identity); "cold mismatch " + $desc) |
if $case[2] then
  one($prime; $label; $kind) as $p |
  require(($p | ran) and ($r | hit) and ($p | identity) == ($r | identity); "partial reuse " + $desc)
else
  require(($r | ran); "fresh compile " + $desc)
end |
if $mode == "strip" then
  one("Warm"; $label; $kind) as $w |
  require(($w | hit) and ($w | identity) == ($c | identity) and ($w.listedOutputs != $c.listedOutputs); "suffix reuse " + $desc)
else . end |
[$mode, $label, $kind, $r.runner, $r.digest.hash[:12], ($r | bytes)[:12]] | @tsv
