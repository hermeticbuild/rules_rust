# Put the unchanged G0.2 relay on both metadata edges of the forwarding chain.
cp double/variants.bzl extra/
{
    echo 'load(":variants.bzl", "choose")'
    sed -e 's/link_deps = \["lib"\]/link_deps = ["through_lib"]/' \
        -e 's/link_deps = \["bridge"\]/link_deps = ["through_bridge"]/' extra/BUILD.bazel.in
    cat "$probe/relays.bzl.in"
} > extra/BUILD.bazel
build Through project on strip T through "$mixed" //extra:app
[[ $(bazel-bin/extra/app) == original ]]
jq -es '
  def raw($label):
    any(.[]; .targetLabel==$label and .runner=="darwin-sandbox"
      and any(.commandArgs[]; contains(".depenv.raw.bindings")));
  all(.[]; .mnemonic!="LegacyDepEnv")
  and raw("//extra:first") and raw("//extra:second") and raw("//extra:app")
' "$root/logs/Through.json"
