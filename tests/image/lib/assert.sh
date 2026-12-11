# shellcheck shell=bash
# Minimal assertion helpers shared by the host-side and in-container tests.
T_PASS=0
T_FAIL=0
T_FAILED=()

ok() {
    T_PASS=$((T_PASS + 1))
    printf '  ok   %s\n' "$1"
}
nok() {
    T_FAIL=$((T_FAIL + 1))
    T_FAILED+=("$1")
    printf '  FAIL %s\n' "$1"
    [[ -z ${2:-} ]] || printf '       %s\n' "${2//$'\n'/$'\n'       }"
}
# check <description> <command...>: passes when the command exits 0
check() {
    local desc=$1 out
    shift
    if out=$("$@" 2>&1); then ok "$desc"; else nok "$desc" "$(tail -n 15 <<<"$out")"; fi
}
# check_fails <description> <command...>: passes when the command exits non-zero
check_fails() {
    local desc=$1 out
    shift
    if out=$("$@" 2>&1); then nok "$desc" "unexpected success: $(tail -n 5 <<<"$out")"; else ok "$desc"; fi
}
# check_eq <description> <expected> <actual>
check_eq() {
    if [[ $2 == "$3" ]]; then ok "$1"; else nok "$1" "expected: $2"$'\n'"actual:   $3"; fi
}
# check_match <description> <extended-regex> <text>
check_match() {
    if grep -qE -- "$2" <<<"$3"; then ok "$1"; else nok "$1" "no match for /$2/ in:"$'\n'"$(head -n 20 <<<"$3")"; fi
}
section() { printf '\n== %s\n' "$*"; }
summary() {
    printf '\n%s: %d passed, %d failed\n' "${1:-tests}" "$T_PASS" "$T_FAIL"
    if [[ $T_FAIL -gt 0 ]]; then
        printf '  failed: %s\n' "${T_FAILED[@]}"
        return 1
    fi
}
