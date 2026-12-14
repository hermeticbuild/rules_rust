# G0.3 B · Binding Cargo metadata through a relay

**Keep the ordinary own-directory path small.** Rust already has `--out-dir` for direct generated env. The earlier G0.2 per-file directory binding remains a candidate for an owner's flag files. Neither identifies a foreign directory re-exported by a second script. Only use a binding when the value and the declared artifact are known. Do not broaden mapping eligibility from these results.

## Reproduce

From a clone containing the G0.2 experiment branch (`git fetch origin cerisier/pm-g02-b` if absent), run `bash experiments/pm-g03-b/replay.sh`. Requires macOS arm64, Bazelisk as `bazel`, Bash, Git and jq. The script prints a new temporary directory. Inspect `logs/<case>.json` and `.log` there. Several negative cases must fail. No production files are changed on this branch.

[Replay](replay.sh) exports `2ea8d0ade` (main), `04d8a2f21` (typed runner startup), `54a1c7462` (G0.2 own directory) and unchanged edge and double fixtures from `b4c17d103`. The two diagnostic diffs apply to temporary exports of startup in order. A mnemonic split chooses writer eligibility separately from later scripts. [The same reader](cargo_records.rs) is copied into the runner and process wrapper. Bazel 9.3.1, Darwin sandbox, two jobs, isolated output bases and local caches, no user rc. Each base keeps one global mode. Some successful links warn about missing SDKSettings.plist.

## Why an origin is needed

- **[Owner00–11](owner.sh).** The isolated direct `rustc-env` case printed `own` in all four layouts. For unmapped writers it used main. Mapped writers needed only the earlier startup changes. All four emitted `HEADER=${pwd}/${out_dir}/self.h`. The current `--out-dir` works for this contract without any extra file.
- **Main, Escapes.** Global strip, no forced opt-in. The old provider relay produced `one two` in both dependency orders. The [external reader](extra/legacy.bzl) opened `key=42.h` with the legacy `${pwd}` convention. A supplied file worked with and without a directory. On main the generated [terminal backslashes](extra/writer.rs) instead folded three records into one. The writer adds one backslash to a value ending in backslashes. The runner treats *every* terminal backslash as a continuation. See `cargo/private/cargo_build_script_runner/{lib.rs:295–321,bin.rs:29–63}`.
- The last three emitted record lines equal the [supplied lines](extra/supplied.env). The [legacy script](extra/supplied.rs) requires one multiline value, while the [generated reader](extra/first.rs) requires three values. A reader cannot choose correctly from those lines alone. Changing continuation parsing globally breaks valid supplied files.
- **Own.** With strip fixed, a mapped writer fed an unmapped script, which opened its header successfully. The mapped compiler had `cfg/bin/edge/writer.out_dir/value.h` but tried `darwin_arm64-fastbuild-F/bin/edge/writer.out_dir/value.h`. The unchanged external BuildInfo producer with a matching directory also failed with `Wrong environment file format`. File equality by itself cannot select a parser.

## What was tried

**[File-local slots](bindings.diff).** David's R14 lines 733–751 associate inputs with the file using them. Its lines 131–134 select script data and tools, missing the `link_deps` directory in this chain. Lines 306–308 leave the separate metadata writer alone. This probe takes only the file-local association. It skips R14's parent guessing, text scanner, blanket `bazel-out` rejection and new provider field. It does not claim to run the full R14 patch.

A private file records kind, line, slot and child. Slot zero is the producer's directory. Other slots refer to declared tree inputs carried in the same order at both ends. The writer matches only a whole absolute env or metadata value against those trees before redaction. The code rejects a used ambiguous root or parent traversal. The next reader resolves the line against typed Files before merging values. A new script builds a fresh table. [The second forwarding](extra/second.rs) reaches the original header through slots 0 → 1 → 2. The ordinary edge table was 19 bytes. The two public env files retain their original formats.

A sidecar with matching owner, adjacent name and private header identifies the generated parser. Supplied files still use the old parser. Carrying these files in `BuildInfo.build_script_data` survives old relays forwarding only DefaultInfo, CrateInfo and DepInfo. It also adds inputs to direct consumers. This uses the existing provider shape but changes what downstream users find in that field.

**[Off, Mix000–111, Relays](layouts.sh).** The binding variant passed with mapping off and in all eight writer / intermediate script / compiler combinations under fixed strip. In the extended chain both intermediate scripts share a layout. Every checked spawn executed in the sandbox. Each binary read the original header despite the decoy. DEP preserved `${out_dir}` and `${input_0}=manual/bazel-out/example`. Two configured copies with different bytes at the same short path both mapped. Both opted-in readers fell back naturally and read `one two` in either order.

**Prime, Resume, Edit.** Priming only the mapped writer under suffix P yielded a disk hit in a fresh output base under suffix Q (same spawn digest prefix `d3d454d2eea1`). The unmapped script and mapped Rustc executed. A separate edit renamed only the emitted header from `key=42.h` to `key=43.h`. All three scripts and the compiler executed. The final table named the new child and the binary printed `original`.

**Legacy, Internal, Public.** Preserving the format alone still broke the modeled external reader. A mapped writer serialized `/cfg/` while the external action staged its configured directory. The [projection experiment](projection.diff) lets the mapped action keep private raw metadata. An ordinary unmapped action supplies the public `BuildInfo.dep_env` only when requested. Its output compared byte-for-byte equal to main. The reader used only the first line and opened `original`. The fresh internal build with both old relays executed zero projections. Requesting the external reader next executed precisely `LegacyDepEnv` and `OldReader`.

**[Through](relay.sh).** Putting the unchanged provider relay on both metadata edges of the three-script chain still gave `original`. The writer and final compiler mapped. Both intermediate scripts ran unmapped and read the private records. No projection ran.

| Logged inputs | Main | Projection variant, internal graph |
| --- | ---: | ---: |
| Edge writer | 150 | 150 |
| Edge middle script | 152 | 153 |
| Edge Rustc | 92 | 94 |
| Each double reader | 154 | 156 |

The extra Rustc inputs were the middle script's raw metadata and binding file. Registration still costs one additional action per writer. These counts describe the small fixtures only.

## Boundaries

A sidecar can survive old provider relays, but the prototype expands directory propagation and flattens data depsets. The contents and order of `build_script_data` become significant. Inspection also found two cases the probe cannot safely generalize.

- If an external producer happens to provide both neighboring filenames, the projection selects `.raw` before checking the header. A bad header then falls back to parsing that file instead of the public one. Filename conventions alone cannot establish provenance.
- The experiment rejects even an in-tree `sub/../x` before checking whether the caller needs mapping.

The projection only handles the modeled unmapped legacy DEP reader. It leaves public forwarded `rustc_env` and flags untouched. Raw files still carry physical paths, which can prevent cache reuse. The process wrapper still treats `${out_dir}` specially in rustc-env. The DEP literal control does not generalize to that grammar.

The experiment does not cover embedded path strings, genuine literals equal to an absolute tree path, arbitrary generated files, stamp resolution, scoped flags, general escaping, Windows, cross targets or remote execution. It does not establish a public contract, acceptance row, production opt-in or approval for any new artifact. Keep direct owner handling separate. Review the cost of private records and a lazy compatibility action before changing generated metadata.
