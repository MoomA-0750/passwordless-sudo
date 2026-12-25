#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_dir}/passwordless-sudo"

pass=0
fail=0

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass=$(( pass + 1 ))
  else
    printf 'FAIL: %s\n  expected: %q\n  actual:   %q\n' "$name" "$expected" "$actual" >&2
    fail=$(( fail + 1 ))
  fi
}

assert_rc() {
  local name="$1" expected="$2" actual="$3"
  assert_eq "${name} (exit code)" "$expected" "$actual"
}

# 1. Syntax check & no python reference
bash -n "$script"
pass=$(( pass + 1 ))

if grep -qE '\bpython3?\b' "$script"; then
  echo "FAIL: python reference still exists in passwordless-sudo" >&2
  fail=$(( fail + 1 ))
else
  pass=$(( pass + 1 ))
fi

# 2. Prepare isolated mock PATH without python / python3
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

mock_bin="${tmp_dir}/bin"
mkdir -p "$mock_bin"

real_date="$(command -v date)"
real_sed="$(command -v sed)"
real_bash="$(command -v bash)"

ln -s "$real_bash" "${mock_bin}/bash"
ln -s "$real_sed" "${mock_bin}/sed"

cat >"${mock_bin}/date" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "+%s" && -n "\${MOCK_NOW:-}" ]]; then
  printf '%s\n' "\$MOCK_NOW"
else
  exec "$real_date" "\$@"
fi
EOF
chmod +x "${mock_bin}/date"

cat >"${mock_bin}/sudo" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${MOCK_SUDO_LOG:-}" ]]; then
  printf '%s\n' "$*" >>"$MOCK_SUDO_LOG"
fi
case "${1:-}" in
  -k) exit 0 ;;
  -n)
    if [[ "${MOCK_SUDO_ON:-0}" == "1" ]]; then
      exit 0
    else
      exit 1
    fi
    ;;
  *)
    echo "unexpected sudo invocation: $*" >&2
    exit 99
    ;;
esac
EOF
chmod +x "${mock_bin}/sudo"

cat >"${mock_bin}/systemctl" <<'EOF'
#!/usr/bin/env bash
if [[ "${MOCK_SYSTEMCTL_FAIL:-0}" == "1" ]]; then
  exit 1
fi
printf '%s\n' "${MOCK_TIMERS_JSON:-[]}"
EOF
chmod +x "${mock_bin}/systemctl"

cat >"${mock_bin}/systemd-analyze" <<'EOF'
#!/usr/bin/env bash
exit "${MOCK_ANALYZE_RC:-0}"
EOF
chmod +x "${mock_bin}/systemd-analyze"

# Verify python3 is truly absent in mock_bin PATH
if PATH="$mock_bin" command -v python3 >/dev/null 2>&1; then
  echo "FAIL: python3 unexpectedly present in mock PATH" >&2
  exit 1
fi

run_cmd() {
  local rc=0
  out="$(PATH="$mock_bin" TZ="${TEST_TZ:-Asia/Tokyo}" "$real_bash" "$script" "$@" 2>&1)" || rc=$?
  last_rc=$rc
  last_out="$out"
}

# 3. Off state
export MOCK_SUDO_ON=0
export MOCK_TIMERS_JSON='[]'
export MOCK_SYSTEMCTL_FAIL=0
export MOCK_ANALYZE_RC=0
export TEST_TZ="Asia/Tokyo"
run_cmd status
assert_rc "status off" 0 "$last_rc"
assert_eq "status off output" "無効: sudo にはパスワードが要ります" "$last_out"

run_cmd check
assert_rc "check off" 1 "$last_rc"
assert_eq "check off output" "off" "$last_out"

# 4. On state without active timer (empty, null, zero, systemctl error)
MOCK_SUDO_ON=1

for case_spec in \
  "empty:[]" \
  "null:[{\"next\":null,\"unit\":\"passwordless-sudo-off-test.timer\"}]" \
  "zero:[{\"next\":0,\"unit\":\"passwordless-sudo-off-test.timer\"}]"
do
  label="${case_spec%%:*}"
  MOCK_TIMERS_JSON="${case_spec#*:}"
  MOCK_SYSTEMCTL_FAIL=0

  run_cmd status
  assert_rc "status on (${label})" 0 "$last_rc"
  assert_eq "status on (${label})" "有効: パスワードなしで sudo が通ります（時間の指定なし）" "$last_out"

  run_cmd check
  assert_rc "check on (${label})" 0 "$last_rc"
  assert_eq "check on (${label})" "on until=none" "$last_out"
done

MOCK_SYSTEMCTL_FAIL=1
run_cmd status
assert_rc "status on (systemctl fail)" 0 "$last_rc"
assert_eq "status on (systemctl fail)" "有効: パスワードなしで sudo が通ります（時間の指定なし）" "$last_out"

run_cmd check
assert_rc "check on (systemctl fail)" 0 "$last_rc"
assert_eq "check on (systemctl fail)" "on until=none" "$last_out"
MOCK_SYSTEMCTL_FAIL=0

# 5. Time calculation boundaries (TZ=Asia/Tokyo, base = 2026-12-25T09:00:00+0900)
base_now="$(TZ=Asia/Tokyo "$real_date" -d '2026-12-25 09:00:00 +0900' +%s)"
export MOCK_NOW="$base_now"
export MOCK_SUDO_ON=1
export TEST_TZ="Asia/Tokyo"

check_status_boundary() {
  local name="$1" delta_sec="$2" usec_frac="$3" expected_left="$4"
  local next_sec=$(( base_now + delta_sec ))
  local next_usec=$(( next_sec * 1000000 + usec_frac ))
  export MOCK_TIMERS_JSON="[{\"next\":${next_usec},\"unit\":\"passwordless-sudo-off-test.timer\"}]"
  run_cmd status
  assert_rc "status ${name}" 0 "$last_rc"
  assert_eq "status ${name}" "有効: パスワードなしで sudo が通ります（残り ${expected_left}）" "$last_out"
}

check_status_boundary "past due (-10s)"      -10    0      "0分、08:59まで"
check_status_boundary "0s"                   0      0      "0分、09:00まで"
check_status_boundary "59s"                  59     0      "0分、09:00まで"
check_status_boundary "60s (1m)"             60     0      "1分、09:01まで"
check_status_boundary "3599s (59m59s)"       3599   0      "59分、09:59まで"
check_status_boundary "3600s (1h0m)"         3600   0      "1時間0分、10:00まで"
check_status_boundary "5400s (1h30m)"        5400   0      "1時間30分、10:30まで"
check_status_boundary "90060s (25h1m)"       90060  0      "25時間1分、10:01まで"
check_status_boundary "with usec fraction"   1800   987654 "30分、09:30まで"

# 6. check ISO 8601 output in JST and UTC, plus pretty JSON & multi-entry JSON
target_sec="$(TZ=Asia/Tokyo "$real_date" -d '2026-12-25 10:30:45 +0900' +%s)"
target_usec=$(( target_sec * 1000000 + 123456 ))
export MOCK_TIMERS_JSON="[{\"next\":${target_usec},\"unit\":\"passwordless-sudo-off-test.timer\"}]"

TEST_TZ="Asia/Tokyo"
run_cmd check
assert_rc "check JST" 0 "$last_rc"
assert_eq "check JST output" "on until=2026-12-25T10:30:45+0900" "$last_out"

TEST_TZ="UTC"
run_cmd check
assert_rc "check UTC" 0 "$last_rc"
assert_eq "check UTC output" "on until=2026-12-25T01:30:45+0000" "$last_out"

TEST_TZ="Asia/Tokyo"
export MOCK_TIMERS_JSON=$'[\n  {\n    "next" : null\n  },\n  {\n    "next" : '"${target_usec}"$'\n  }\n]'
run_cmd check
assert_rc "check pretty multi-entry JSON" 0 "$last_rc"
assert_eq "check pretty multi-entry JSON output" "on until=2026-12-25T10:30:45+0900" "$last_out"

# 7. sudo -k contract: status clears timestamp cache, check does not
sudo_log="${tmp_dir}/sudo.log"
export MOCK_SUDO_LOG="$sudo_log"
: >"$sudo_log"
run_cmd status
assert_eq "status calls sudo -k then -n true" $'-k\n-n true' "$(cat "$sudo_log")"

: >"$sudo_log"
run_cmd check
assert_eq "check calls only sudo -n true" '-n true' "$(cat "$sudo_log")"
unset MOCK_SUDO_LOG

# 8. Help, unknown subcommand, invalid timespan
run_cmd --help
assert_rc "--help" 0 "$last_rc"
if [[ "$last_out" == *"passwordless-sudo on [時間]"* && "$last_out" == *"passwordless-sudo check"* ]]; then
  pass=$(( pass + 1 ))
else
  echo "FAIL: --help output missing expected lines: $last_out" >&2
  fail=$(( fail + 1 ))
fi

run_cmd invalid-subcommand
assert_rc "invalid subcommand" 2 "$last_rc"

MOCK_ANALYZE_RC=1
run_cmd on bad-duration
assert_rc "invalid duration" 2 "$last_rc"

printf 'Tests passed: %d, failed: %d\n' "$pass" "$fail"
(( fail == 0 ))
