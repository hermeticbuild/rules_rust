# Joint path mapping experiment

**Diagnostic only.** A generated Rust library, two Cargo scripts, a host proc macro and a stamped binary can share one graph with path mapping enabled. The experiment demonstrates that these choices can run together on this graph. It does not resolve variant identity, arbitrary Cargo relays or general toolchain strings.

## Reproduce

Use the repository root on the joint branch. Fetch the three diagnostic histories into the same clone if needed. The replay exports the exact commits below into a fresh temporary directory. It leaves the checkout unchanged. Run on macOS arm64 with Bazelisk as `bazel`, Git, Bash, tar and jq.

```bash
git fetch origin cerisier/pm-g02-a cerisier/pm-g02-b cerisier/pm-g02-c
USE_BAZEL_VERSION=8.7.0 bash g02/joint/run.sh
USE_BAZEL_VERSION=9.3.1 bash g02/joint/run.sh
```

[run.sh](run.sh) exports B, applies the A experiment, then takes only the status changes under `rust/private` from C. The A patch needs a single line of context where A and B register adjacent wrapper options. No public provider change is required for this graph. The last build uses [check.jq](check.jq) to compare action owners, configured roots, actual layouts, execution digests and output bytes.

| Input | Revision or patch |
| --- | --- |
| Common rules_rust parent | `2ea8d0ade7437669b56f41d407a8598669447ffe` |
| A · Generated filenames and an experimental input digest | `aab244edf5a5c4de1d28ae2c52119791f7510418:g02/a/input-bytes.patch` |
| B · Cargo runner startup and file ownership | `54a1c746266964dfe2416530d34e46b4b8ea1395` |
| C · Stable status symlink and volatile status runfiles | `1ab213da719a01039577a86a9491a44c6801693b` |

Both replays exited 0 on 14 December 2026. Each checked the resolved module directory against the requested export and matched the failure of the original forced runner before testing the combined changes.

## What the binary reads

The first script writes `writer.out_dir/marker`. A generated Rust crate reads that file using the script's environment output. A second script receives the same path through `DEP_JOINT_FILE`, opens it and writes `read-` plus its contents to a different file also named `marker`. The app reads that second file during compilation. A host proc macro opens its own data at expansion time. The last value comes from stable workspace status. A successful link alone would miss wrong-file selection.

| Experiment | Observation on the Darwin sandbox |
| --- | --- |
| Unmodified parent, mapping off | `cedar read-cedar 73 41` |
| Same parent, forced opt-in | Cargo runner could not execute rustc for its target query. The test requires that specific failure. |
| Combined prototype, off, cold A, warm B and independently cold B | `cedar read-cedar 73 41` in every run |
| Replace only the writer's input with `maple` | `maple read-maple 73 41`. The writer compile, both scripts, carrier compile and final compile ran. |
| Then change only the macro data from 73 to 89 | `maple read-maple 89 41`. Only the app compiler ran among the eight actions. |

## How to read the cache evidence

On each Bazel version, all eight fixture actions used mapped executables, ran in a sandbox in cold A and cold B, and hit the disk cache in warm B. Within each version, each action's digest and output contents agreed across those three runs. Five changed configured roots, covering both script executions, the generated library, stamp resolution and the app compile. Both script compilers and the proc macro retained their exec configuration paths. Their three hits prove ordinary reuse only.

The replay fixes `STABLE_JOINT=41` and `SOURCE_DATE_EPOCH=1700000000`. It isolates the output bases and uses a separate disk cache for cold B. The two marker paths and staged volatile status are visible in the final compiler's mapped inputs. On both versions the expanded JSON logger stopped enumerating some inputs at an Apple SDK directory. Use the saved `Host.aquery` to check the declared `host.txt` input and the actual change of the binary to verify consumption. The linker also emitted a nonfatal warning about the SDK's missing `SDKSettings.plist`.

**Limits.** This fixture has one configuration of the generated library at a time. The reader writes its own output. It does not forward another producer's physical path. The direct toolchain in this fixture is separate from the downstream generated Apple linker experiment. No production opt-ins, remote execution, Windows behavior or compatibility of other callers is established here.
