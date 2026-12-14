# G0.3 B follow-up · Explicit Cargo provenance

**An optional field removed a demonstrated ambiguity.** The field is visible on the public `BuildInfo` provider, including through `hasattr`. Its underscore does not hide this API change. This is a separate diagnostic on top of the [earlier projection](../projection.diff), with no production edits or request to activate mapping.

Run `bash experiments/pm-g03-b/field/replay.sh` with the [original prerequisites](../REPORT.md#reproduce). The script exports the same pins, uses Bazel 9.3.1 with fixed strip and two jobs on Darwin arm64, and prints its temporary log directory. The explicit variant has its own output base and disk cache.

## Evidence

- **Main → Guess → Internal.** An [old constructor](adjacent.diff) supplied `provided.env` plus two unrelated neighbors under the same owner. Main read `foo` and `bar` joined by a newline. The previous projection staged only `.raw` and `.raw.bindings` among the three files. It read `wrong-neighbor` even with an unrelated table header. The [explicit variant](explicit.diff) staged only the public env file and restored the original value. Supplied `cargo_dep_env` files passed with and without their optional directory.
- **Internal.** The unchanged provider relay passed both configured copies in either order. The three-script chain put the same relay on both metadata edges. The writer and final compiler mapped. Both intermediate scripts ran unmapped. Rustc staged the original and the same-named decoy under `cfg`. The binary printed `original`. The public reader still worked without understanding the new field.
- **Internal → Public.** No projection ran for the seven internal targets. Requesting the old external reader next ran only `LegacyDepEnv` and `OldReader`. Public metadata matched main byte for byte. The reader opened the header using only the first line. The edge Rustc logged 93 inputs, compared with 94 for the earlier projection and 92 on main. The table remained an input. Rustc no longer staged raw DEP metadata.
- **Data-base and Data-explicit.** The cquery comparison retained the same provider identifier and ordered script data, including `[supplied.env, lib.rs]` on the generated writer. Only the three generated producers exposed the new field. The old external constructor and both supplied targets omitted it.

## Contract and limits

The field carries the raw metadata File, binding table File and ordered foreign directories from declared Cargo dependencies. The existing `out_dir` remains slot zero. Old producers without the field keep their public file and parser. `build_script_data` is constructed exactly as on main. The follow-up avoids inspecting unrelated script data to infer slots and does not address arbitrary data or tool paths. It still registers one projection per producer and carries directory lists.

Static review found three untested cases. Reconstructing a provider from only its old fields loses the association. The [first diff](../bindings.diff) reads optional `dep_env` and `rustc_env` unguarded on unrelated transitive instances at lines 36 and 255. The wrapper matches selected env files against transitive producers, while [input staging](explicit.diff) only adds the table for the direct build script. A transitive file selected through `rustc_env_files` may therefore lack its table.

Keep the direct own-directory mechanism. Review whether the public addition and compatibility action are justified before taking this direction. The [earlier limitations](../REPORT.md#boundaries) on literals, flags, arbitrary paths and platform coverage remain.
