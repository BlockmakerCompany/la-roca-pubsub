#!/usr/bin/env bash
# ==============================================================================
# La Roca — Foreground C Unit Test Runner for Pure Assembly Modules
# Usage:
#   ./tests/run_unit_tests.sh                  # Run all *_test.c under src/
#   ./tests/run_unit_tests.sh src/crypto       # Run tests in a specific folder
#   ./tests/run_unit_tests.sh src/http/foo_test.c  # Run a single module test
# ==============================================================================
set -euo pipefail

TARGET="${1:-src}"
TMP_DIR="$(mktemp -d /tmp/laroca_unit_XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

if [[ ! -e "$TARGET" ]]; then
    echo "[ERROR] Target path not found: $TARGET" >&2
    exit 1
fi

# Accept both the module-sibling convention ([module]_test.c) and the
# directory convention used by tests/unit (test_<area>.c).
mapfile -t TEST_FILES < <(find "$TARGET" -type f \
    \( -name '*_test.c' -o -name 'test_*.c' \) | sort)

if [[ ${#TEST_FILES[@]} -eq 0 ]]; then
    echo "[INFO] No C unit test files found under '$TARGET'."
    exit 0
fi

PASSED=0
FAILED=0

for test_c in "${TEST_FILES[@]}"; do
    # Default: the module under test is the sibling .asm. A test living outside
    # src/ (e.g. tests/unit/) can point at its module with "// ASM: path".
    asm_line="$(grep -m1 '^// ASM:' "$test_c" || true)"
    if [[ -n "$asm_line" ]]; then
        asm_src="${asm_line#// ASM:}"
        asm_src="${asm_src#"${asm_src%%[![:space:]]*}"}"
    elif [[ "$test_c" == *_test.c ]]; then
        asm_src="${test_c%_test.c}.asm"
    else
        asm_src="${test_c%.c}.asm"
    fi
    base_name="$(basename "$test_c" .c)"

    if [[ ! -f "$asm_src" ]]; then
        echo "[FAIL] $test_c -> Missing matching source: $asm_src"
        FAILED=$((FAILED + 1))
        continue
    fi

    # Build primary module object (engine-wide include dirs so pure modules
    # can pull config.inc, cluster.inc and syscalls.inc like the Makefile).
    main_obj="$TMP_DIR/${base_name}.o"
    if ! nasm -f elf64 -I src/ -I src/core/ -I src/include/ "$asm_src" -o "$main_obj"; then
        echo "[FAIL] $test_c -> NASM assembly error in $asm_src"
        FAILED=$((FAILED + 1))
        continue
    fi

    objs=("$main_obj")

    # Optional: compile extra Pure helper dependencies declared via "// DEPS: path/a.asm path/b.asm"
    deps_line="$(grep -m1 '^// DEPS:' "$test_c" || true)"
    if [[ -n "$deps_line" ]]; then
        deps_str="${deps_line#// DEPS:}"
        for dep_asm in $deps_str; do
            dep_obj="$TMP_DIR/$(basename "${dep_asm%.asm}")_${RANDOM}.o"
            nasm -f elf64 -I src/ -I src/core/ -I src/include/ "$dep_asm" -o "$dep_obj"
            objs+=("$dep_obj")
        done
    fi

    test_bin="$TMP_DIR/${base_name}_test"
    if ! gcc -no-pie -Wall -Wextra -Werror "$test_c" "${objs[@]}" -o "$test_bin"; then
        echo "[FAIL] $test_c -> GCC compilation/warning error"
        FAILED=$((FAILED + 1))
        continue
    fi

    # Execute strictly in foreground
    if "$test_bin"; then
        PASSED=$((PASSED + 1))
    else
        echo "[FAIL] $test_c -> Assertion or runtime failure (exit $?)"
        FAILED=$((FAILED + 1))
    fi
done

echo "----------------------------------------"
echo "Unit Tests Summary: $PASSED passed, $FAILED failed"
[[ $FAILED -eq 0 ]]
