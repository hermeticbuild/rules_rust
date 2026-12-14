#!/usr/bin/env bash
set -euo pipefail
home=$(cd "$(dirname "$0")/.." && pwd -P)
argv=()
found=0
for arg in "$@"; do
  case "$arg" in
    */A-server.jar) arg="$home/fixed.jar"; found=1 ;;
  esac
  argv+=("$arg")
done
if [[ $found == 0 ]]; then echo "Missing server JAR" >&2; exit 1; fi
exec "$home/original/bin/java" "${argv[@]}"
