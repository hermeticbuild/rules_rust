# Configured outputs retain their original paths in the execution log.
def actions($log):
  [$log[] | select(.targetLabel | startswith("//:")) |
    {id: (.targetLabel + " " + .mnemonic),
     root: (.listedOutputs[0] | split("/")[1]),
     mapped: (.commandArgs[0] | startswith("bazel-out/cfg/")),
     runner, cacheHit, key: .digest.hash,
     outputs: ([.actualOutputs[] | [(.path | sub("^bazel-out/[^/]+/";"")), .digest.hash]] | sort)}]
  | sort_by(.id);
def ran: .mapped and (.runner == "darwin-sandbox") and (.cacheHit == false);
def check($ok; $why): if $ok then . else error($why) end;

actions($a) as $first | actions($b) as $warm | actions($cold) as $fresh |
actions($edit) as $change | actions($host) as $last |
["//:app RustStampEnv","//:app Rustc","//:carrier Rustc","//:expand Rustc",
 "//:reader CargoBuildScriptRun","//:reader_ Rustc","//:writer CargoBuildScriptRun","//:writer_ Rustc"] as $ids |
check(([$first,$warm,$fresh] | all(map(.id) == $ids)); "missing or duplicate spawns") |
[range(8) as $i |
  $first[$i] as $x | $warm[$i] as $y | $fresh[$i] as $z |
  check(($x|ran) and ($z|ran) and $y.mapped and $y.cacheHit and $y.runner == "disk cache hit"; $x.id + " execution") |
  check(($x.key|length)==64 and $x.key==$y.key and $y.key==$z.key and $z.root==$y.root; $x.id + " digest") |
  check($x.outputs==$y.outputs and $x.outputs==$z.outputs and ($x.outputs|length)>0; $x.id + " bytes") |
  {id:$x.id, cross_config:($x.root != $y.root)}] |
check(([.[]|select(.cross_config)|.id] == [$ids[0],$ids[1],$ids[2],$ids[4],$ids[6]]); "wrong set of changed roots") |
check(($change | map(.id))==[$ids[1],$ids[2],$ids[4],$ids[6],$ids[7]] and ($change|all(ran)); "Cargo mutation") |
check(($last|map(.id))==[$ids[1]] and ($last[0]|ran) and $last[0].outputs != $change[0].outputs; "host mutation")
