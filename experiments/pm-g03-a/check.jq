def require($ok; $why): if $ok then . else error($why) end;
def run($r): map(select(.run == $r));
def hits: map(select(.cacheHit and .runner == "disk cache hit")) | length;
def ran: map(select(.cacheHit == false and .runner == "darwin-sandbox")) | length;
def mapped: any(.commandArgs[]; startswith("--out-dir=bazel-out/cfg/"));
def artifacts: map([.targetLabel, .mnemonic, .digest.hash, .actualOutputs[0].digest.hash]) | sort;
def path: [.inputs[] | select(.path | contains("libchoice-"))];
def selected:
  (path | length == 1) and
  ((path[0].path) as $p |
    any(.commandArgs[]; . == "--extern=choice=" + $p) and
    any(.commandArgs[]; endswith("\n" + $p)));

def config:
  . as $q |
  [.results[] as $r | .configurations[] | select(.id == $r.configurationId and (.isTool | not)) |
    {label: $r.target.rule.name, checksum,
     affected: [.fragmentOptions[].options[] | select(.name == "affected by starlark transition").value]}] |
  require(length == 3 and all(.[]; .affected == ["[]"]); "unexpected cquery configuration") |
  {leaves: [.[] | select(.label == "//diamond:counter").checksum] | sort,
   top: (.[] | select(.label == "//diamond:counter_lr").checksum)};

[inputs | select(.configurations or (.targetLabel // "" | startswith("//diamond:"))) |
  .run = (input_filename | split("/")[-1] | split(".")[0])] |
(run("Config-one")[0] | config) as $a |
(run("Config-two")[0] | config) as $b |
require($a.leaves == $b.leaves and $a.leaves == ([$a.top, $b.top] | unique); "leaf configurations changed") |
require((run("Warm") | hits == 10 and ran == 2 and
  all(.[]; .cacheHit == mapped and (mapped or (.targetLabel | test("_lr$|_rl$"))))); "expected two fallback links") |
require((run("Edit") | hits == 5 and ran == 7); "expected reuse on one arm") |
require((run("PluginSelected") | map(select(.targetLabel == "//diamond:plugin")) |
  length == 1 and (.[0] | selected)); "wrong plugin input") |
require((run("PluginAlways") | map(select(.targetLabel == "//diamond:plugin")) |
  length == 1 and (.[0] | selected | not)); "plugin control") |
. as $runs |
(
  ["Cold-strip", "Mixed", "Full"][] as $r |
  $runs | run($r) | map(select(.targetLabel == "//diamond:nested")) |
  require(all(.[]; selected and ((path[0].path | endswith("_meta.rlib")) == ($r == "Cold-strip"))); $r) |
  group_by(path[0].digest.hash) |
  require(length == 2 and all(.[]; map(.mnemonic) | sort ==
    (if $r == "Full" then ["Rustc"] else ["Rustc", "RustcMetadata"] end)); $r) |
  [$r, (.[] | .[0] | path[0].digest.hash[:12])] | @tsv
),
(
  ["strip", "off"][] as $mode |
  ($runs | run("Prime-" + $mode)) as $p |
  ($runs | run("Resume-" + $mode)) as $r |
  ($runs | run("Cold-" + $mode)) as $c |
  require(($p|length) == 3 and ($p|ran) == 3 and
    ([$p[].mnemonic] | sort) == ["Rustc","RustcMetadata","RustcMetadata"]; "prime " + $mode) |
  require(($r|hits) == 3 and ($r|ran) == 9 and ($r|map(select(.cacheHit))|artifacts) == ($p|artifacts); "resume " + $mode) |
  require(($c|ran) == 12 and ($c|artifacts) == ($r|artifacts); "cold mismatch " + $mode) |
  [$mode, ($r|hits), ($r|ran), ($r[]|select(.targetLabel == "//diamond:nested_lr")|.actualOutputs[0].digest.hash[:12])] | @tsv
),
(
  ["rules_rust-main", "selected"][] as $tree |
  ($runs | run("Cost-" + $tree + "-P")) as $p |
  ($runs | run("Cost-" + $tree + "-U")) as $u |
  ($runs | run("Unrelated-" + $tree)) as $v |
  require(($p|ran) == 5 and ($v|hits) == 5 and ($u|artifacts) == ($v|artifacts); "unused define " + $tree) |
  require(if $tree == "selected" then ($u|hits) == 5 and ($u|artifacts) == ($p|artifacts)
          else ($u|ran) == 5 and ($u|artifacts) != ($p|artifacts) end; "suffix " + $tree) |
  [$tree, ($u|hits), ($v|hits)] | @tsv
)
