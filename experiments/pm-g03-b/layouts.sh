# Sourced by replay.sh. Keep the global flag fixed in each output base.
build Off trial off off F off None "${old[@]}" //edge:forward //extra:old_reader //extra:app
check_old
[[ $(bazel-bin/extra/app) == original ]]
cmp "$root/saved/writer.depenv" bazel-bin/edge/writer.depenv
cmp "$root/saved/reader.env" bazel-bin/edge/reader.env
cmp "$root/saved/extra.depenv" bazel-bin/extra/writer.depenv
[[ $(tail -3 bazel-bin/extra/writer.depenv) == "$(cat extra/supplied.env)" ]]

for mix in 000 001 010 011 100 101 110 111; do
    opt=None
    if [[ $mix == 1?? ]]; then opt="$opt|G03Writer"; fi
    if [[ $mix == ?1? ]]; then opt="$opt|CargoBuildScriptRun"; fi
    if [[ $mix == ??1 ]]; then opt="$opt|Rustc(Metadata)?"; fi
    build "Mix$mix" trial on strip "Q$mix" "$mix" "$opt" //edge:forward //extra:app
    [[ $(bazel-bin/edge/forward) == forwarded ]]
    [[ $(bazel-bin/extra/app) == original ]]
    [[ $(cat bazel-bin/edge/reader.out_dir/token) == '${out_dir}' ]]
    grep -Fxq $'E\t0\t1\tvalue.h' bazel-bin/edge/reader.depenv.bindings
    grep -Fxq $'E\t1\t2\tkey=42.h' bazel-bin/extra/second.depenv.bindings
    jq -es --arg mix "$mix" '
      def ran($label;$n):
        map(select(.targetLabel==$label)) | length == 1 and (.[0] |
          .runner=="darwin-sandbox" and .cacheHit==false and
          ((.commandArgs[0]|startswith("bazel-out/cfg/"))==($mix[$n:$n+1]=="1")));
      ran("//edge:writer";0) and ran("//edge:reader";1) and ran("//edge:forward";2)
      and ran("//extra:writer";0) and ran("//extra:first";1) and ran("//extra:second";1) and ran("//extra:app";2)
    ' "$root/logs/Mix$mix.json"
done

all="$mixed|CargoBuildScriptRun"
build Relays trial on strip R relay "$all" "${old[@]}" //edge:forward
check_old
jq -es '
  def mapped: .commandArgs[0] | startswith("bazel-out/cfg/");
  (map(select(.targetLabel=="//double:writer" and mapped)) | length==2)
  and (map(select((.targetLabel=="//double:lr" or .targetLabel=="//double:rl") and (mapped|not))) | length==2)
' "$root/logs/Relays.json"

build Prime trial on strip P shared "$mixed" //edge:writer
build Resume trial fresh strip Q shared "$mixed" //edge:forward
[[ $(bazel-bin/edge/forward) == forwarded ]]
jq -es --slurpfile prime "$root/logs/Prime.json" '
  def at($label): map(select(.targetLabel==$label)) | if length==1 then .[0] else error("missing spawn") end;
  (at("//edge:writer") | .runner=="disk cache hit" and .digest.hash==($prime|at("//edge:writer").digest.hash))
  and (at("//edge:reader") | .runner=="darwin-sandbox" and .cacheHit==false)
  and (at("//edge:forward") | .runner=="darwin-sandbox" and .cacheHit==false)
' "$root/logs/Resume.json"

sed -i '' 's/key=42.h/key=43.h/g' extra/writer.rs
build Edit trial on strip Q101 101 "$mixed" //extra:app
[[ $(bazel-bin/extra/app) == original ]]
grep -Fxq $'E\t1\t2\tkey=43.h' bazel-bin/extra/second.depenv.bindings
cp "$probe/extra/writer.rs" extra/writer.rs
source "$probe/owner.sh"
