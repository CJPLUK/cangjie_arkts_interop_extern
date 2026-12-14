#!/bin/sh
set -e

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEVECO="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
CANGJIE_SDK="${CANGJIE_SDK:-$HOME/.cangjie-sdk/6.1/cangjie}"
SYSROOT_INCLUDE="$DEVECO/sdk/default/openharmony/native/sysroot/usr/include"
WORK="$ROOT/.hostcheck"

SDK_CANGJIE_HOME="$CANGJIE_SDK/build-tools"
mkdir -p "$WORK"
cd "$ROOT"

sdk_cjc_ignoring_host_cangjie_home() {
    CANGJIE_HOME="$SDK_CANGJIE_HOME" "$SDK_CANGJIE_HOME/bin/cjc" "$@"
}

run_logged_or_show_log() {
    log="$1"
    shift
    if ! "$@" > "$log" 2>&1; then
        cat "$log"
        exit 1
    fi
}

echo "== cjc src"
run_logged_or_show_log "$WORK/cjc.log" sdk_cjc_ignoring_host_cangjie_home --package src \
    --output-type=staticlib --import-path "$WORK" --output-dir "$WORK" -o libsrc.a

for source in native/ops.cpp native/backend.cpp; do
    for mode in "" -DNDEBUG; do
        echo "== c++ -fsyntax-only $mode $source"
        c++ -std=c++17 -fsyntax-only -Wall -Wextra -Werror $mode -idirafter "$SYSROOT_INCLUDE" -Inative "$source"
    done
done

echo "== budget_test"
c++ -std=c++17 -O2 native/budget_test.cpp -o "$WORK/budget_test"
run_logged_or_show_log "$WORK/budget_test.log" "$WORK/budget_test"
tail -1 "$WORK/budget_test.log"
