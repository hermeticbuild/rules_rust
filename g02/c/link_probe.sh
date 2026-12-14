#!/bin/sh
# Intentionally stop after observing what the custom linker receives.
check() {
    if test -f "$2" && test "$(cat "$2")" = 'SECTIONS {}'; then
        echo "$1=ok" >&2
    else
        echo "$1=missing" >&2
    fi
}
echo "EXECUTABLE=exact" >&2
for arg in "$@"; do
    case "$arg" in
        -Wl,-T,*) check FLAG "${arg#-Wl,-T,}";;
        -LIBPATH:*) check ARGENV "${arg#-LIBPATH:}/linker.ld";;
    esac
done
check ENV "$LIB/linker.ld"
exit 17
