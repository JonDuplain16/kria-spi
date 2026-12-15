#!/bin/bash
# Firmware regression without a board: compile the real firmware sources (sw/app/src) for this
# PC against host/fwsim (BSP + lwIP shims, register-level PL model), run it, and run the same
# host test suite that is used on the hardware against it over localhost UDP.
#   host/fwsim/run.sh [soak-count]
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
XR=${XILINX_ROOT:-/c/Xilinx}
GCC=${HOST_GCC:-$(ls "$XR"/Vivado/2024.2/tps/mingw/*/win64.o/nt/bin/gcc.exe 2>/dev/null | tail -1)}
[ -x "$GCC" ] || GCC=$(command -v gcc)
[ -n "$GCC" ] || { echo "no host gcc found (set HOST_GCC)"; exit 1; }
PY=$(command -v py || command -v python3 || command -v python)
OUT=$ROOT/build/fwsim
mkdir -p "$OUT"
export PATH="$(dirname "$GCC"):$PATH"
SRC=$(ls "$ROOT"/sw/app/src/*.c | grep -v /board.c)
# low image base without ASLR: static buffers get addresses below 4 GB, like on the target
build() {
    "$GCC" -O2 -g -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers -fno-strict-aliasing \
        -DFWSIM -I"$HERE/shim" -I"$ROOT/sw/app/src" $SRC "$HERE/fwsim.c" "$HERE/pl_model.c" \
        -Wl,--image-base,0x10000000 "$@" -o "$OUT/fwsim.exe" -lws2_32 2> "$OUT/compile.log"
}
# (older linkers have no ASLR switches, and no ASLR by default)
build -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va || build || { cat "$OUT/compile.log"; exit 1; }
grep -i "warning" "$OUT/compile.log" && echo "(compiler warnings above)"
rc=0
for lanes in 4 3; do
    FWSIM_LANES=$lanes "$OUT/fwsim.exe" > "$OUT/fw_$lanes.log" 2>&1 &
    pid=$!
    sleep 1
    echo "=== zlink test, $lanes lanes"
    "$PY" "$ROOT/host/zlink.py" --ip 127.0.0.1 test --sim > "$OUT/test_$lanes.log" 2>&1 || rc=1
    grep -E "FAIL|RESULT|Error|error" "$OUT/test_$lanes.log" || true
    echo "=== zlink soak, $lanes lanes"
    "$PY" "$ROOT/host/zlink.py" --ip 127.0.0.1 soak -n ${1:-150} --echo > "$OUT/soak_$lanes.log" 2>&1 || rc=1
    tail -1 "$OUT/soak_$lanes.log"
    kill $pid 2>/dev/null || true
    wait $pid 2>/dev/null || true
    grep -q "FWSIM ERROR" "$OUT/fw_$lanes.log" && { grep "FWSIM ERROR" "$OUT/fw_$lanes.log"; rc=1; }
done
echo "=== host library against the lossy mock"
"$PY" "$ROOT/host/tests/mock_board.py" | tail -1 || rc=1
[ $rc = 0 ] && echo "FWSIM PASS" || echo "FWSIM FAIL (logs in build/fwsim)"
exit $rc
