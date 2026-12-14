#!/usr/bin/env bash
# Build the one changed Java class against an unmodified official server.
set -euo pipefail
probe=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "${1:?empty scratch directory}" && pwd -P)
rust=$(cd "${2:?rules_rust git checkout}" && pwd -P)
bazelsrc=$(cd "${3:?bazel git checkout}" && pwd -P)
jdk=${JAVA_HOME:?JDK 25 required}
export USE_BAZEL_VERSION=${4:?Bazel version}
revision=2ea8d0ade7437669b56f41d407a8598669447ffe
fix=248ac8a97911fea97fb6c066fe355dfed77ca2e0
src=src/main/java/com/google/devtools/build/lib/analysis/actions/StrippingPathMapper.java
case $USE_BAZEL_VERSION in
    10.0.0rc4) base=85df8b6025b6e698da6a03ef030d4b0a5460d1d4 ;;
    9.3.1) base=fee2bf2d1c14bc2096068a4d46f1842472092044 ;;
    8.7.0) base=a6d8d66737d56766c0f5377c62ccf2ee562a1a47 ;;
    *) exit 2 ;;
esac
cd "$root"
mkdir rules_rust fixed logs direct
git -C "$rust" archive "$revision" | tar -xf - -C rules_rust
cp -R "$probe/fixture" direct/audit
mv direct/audit/MODULE.bazel.in direct/MODULE.bazel
mv direct/audit/BUILD.bazel.in direct/audit/BUILD.bazel
printf '%s\n' "$USE_BAZEL_VERSION" > version
install=$(cd direct && bazel --batch --ignore_all_rc_files --output_base="$root/info" info install_base)
git -C "$bazelsrc" archive "$base" "$src" | tar -xf -
if [[ $USE_BAZEL_VERSION == 10.0.0rc4 ]]; then
    git -C "$bazelsrc" diff "$fix^" "$fix" -- "$src" > change.patch
else
    cp "$probe/older.patch" change.patch
fi
git apply --check change.patch
git apply change.patch
"$jdk/bin/javac" --version
"$jdk/bin/javac" -proc:none -cp "$install/A-server.jar" -d classes "$src"
mkdir fixed/bin
cp "$probe/java.sh" fixed/bin/java
chmod +x fixed/bin/java
ln -s "$install/embedded_tools/jdk" fixed/original
cp "$install/A-server.jar" fixed/fixed.jar
"$jdk/bin/jar" --update --file fixed/fixed.jar -C classes .
shasum -a 256 change.patch "$src" "$install/A-server.jar" fixed/fixed.jar
