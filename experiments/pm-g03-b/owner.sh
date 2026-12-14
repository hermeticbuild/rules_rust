# Sourced by replay.sh. The startup revision leaves the env writer and reader unchanged.
cp -R "$probe/owner" .
cp owner/BUILD.bazel.in owner/BUILD.bazel
mkdir "$root/startup"
git -C "$probe/../.." archive 04d8a2f219a1e6f4002e0cbfecccd1216901c253 | tar -xf - -C "$root/startup"
for mix in 00 01 10 11; do
    version=base
    opt=None
    if [[ $mix == 1? ]]; then
        version=startup
        opt='CargoBuildScriptRun'
    fi
    if [[ $mix == ?1 ]]; then opt="$opt|Rustc(Metadata)?"; fi
    build "Owner$mix" "$version" on strip "O$mix" "owner$mix" "$opt" //owner:app
    [[ $(bazel-bin/owner/app) == own ]]
    [[ $(cat bazel-bin/owner/writer.env) == 'HEADER=${pwd}/${out_dir}/self.h' ]]
    jq -es --arg mix "$mix" '
      def ran($target;$n):
        map(select(.targetLabel==$target)) | length == 1 and (.[0] |
          .runner=="darwin-sandbox" and .cacheHit==false and
          ((.commandArgs[0]|startswith("bazel-out/cfg/"))==($mix[$n:$n+1]=="1")));
      ran("//owner:writer";0) and ran("//owner:app";1)
    ' "$root/logs/Owner$mix.json"
done
