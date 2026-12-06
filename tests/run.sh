#!/usr/bin/env bash
# End-to-end tests. Installs the package into scratch projects, then checks that
# scripts/check.sh passes correct code and catches each kind of bug it promises to.
#
# Usage: tests/run.sh [-k] [-l] [test-name...]
#   -k          keep the scratch folder (it is always kept when a test fails)
#   -l          list the tests
#   test-name   run only these tests (default: all)
#
# Needs bash, git, CMake 3.19+, a C/C++ compiler with sanitizers, clang-tidy 19+,
# jq, and python3. CC, CXX, CMAKE_GENERATOR, and GUARDRAILS_CLANG_TIDY pass through.

set -o pipefail

repo=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$repo/tests/fixtures/cmake
skill_rel=.agents/skills/c-cpp-guardrails
check_rel=$skill_rel/scripts/check.sh
hook_rel=$skill_rel/scripts/stop-hook.sh
version=$(tr -d '[:space:]' <"$repo/VERSION")

all_tests="install clean_pass ubsan asan hardening tsan cxx_build_error c_build_error \
tidy_findings guards no_tests if_changed_and_hook custom_build tidy_config"

keep=0
selected=""
while [ $# -gt 0 ]; do
  case $1 in
    -k) keep=1 ;;
    -l) for t in $all_tests; do echo "$t"; done; exit 0 ;;
    -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "run.sh: unknown option $1" >&2; exit 2 ;;
    *) selected="$selected $1" ;;
  esac
  shift
done
[ -n "$selected" ] || selected=$all_tests

# Scratch repositories get a fixed identity and ignore the user's git config
# (commit signing, hooks, templates).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=tests GIT_AUTHOR_EMAIL=tests@example.invalid
export GIT_COMMITTER_NAME=tests GIT_COMMITTER_EMAIL=tests@example.invalid

# A space in the path catches quoting bugs.
tmp=${TMPDIR:-/tmp}
work=$(mktemp -d "${tmp%/}/guardrails tests.XXXXXX") || exit 2
work=$(cd "$work" && pwd -P)

# ---- tools --------------------------------------------------------------------
find_clang_tidy() {  # same search as check.sh
  if [ -n "${GUARDRAILS_CLANG_TIDY:-}" ]; then echo "$GUARDRAILS_CLANG_TIDY"; return; fi
  local c path major
  for c in clang-tidy clang-tidy-25 clang-tidy-24 clang-tidy-23 clang-tidy-22 clang-tidy-21 clang-tidy-20 \
           clang-tidy-19 /opt/homebrew/opt/llvm/bin/clang-tidy /usr/local/opt/llvm/bin/clang-tidy; do
    path=$(command -v "$c" 2>/dev/null) || continue
    major=$("$path" --version 2>/dev/null | sed -n 's/.*LLVM version \([0-9][0-9]*\).*/\1/p' | head -n 1)
    if [ "${major:-0}" -ge 19 ]; then echo "$path"; return; fi
  done
}

missing=""
for t in git cmake jq python3; do command -v "$t" >/dev/null 2>&1 || missing="$missing $t"; done
tidy=$(find_clang_tidy)
[ -n "$tidy" ] || missing="$missing clang-tidy-19+"
if [ -n "$missing" ]; then
  echo "run.sh: missing tools:$missing" >&2
  exit 2
fi

echo "== Environment"
echo "  cmake:      $(cmake --version | head -n 1)"
echo "  C compiler: $("${CC:-cc}" --version 2>&1 | head -n 1)"
echo "  C++:        $("${CXX:-c++}" --version 2>&1 | head -n 1)"
echo "  clang-tidy: $tidy ($("$tidy" --version | sed -n 's/.*LLVM version \([0-9.]*\).*/\1/p' | head -n 1))"
echo "  generator:  ${CMAKE_GENERATOR:-default} (ninja $(command -v ninja >/dev/null 2>&1 && echo found || echo not found))"
echo "  scratch:    $work"
echo

# ---- helpers ------------------------------------------------------------------
proj=""      # project folder the current test works in
out=""       # output of the last command
status=0     # exit status of the last command
last=""      # description of the last command
problem=""   # first assertion that failed in the current test

fail() { [ -n "$problem" ] || problem=$1; return 1; }

expect_status() {
  [ "$status" = "$1" ] || fail "expected exit status $1 from '$last', got $status"
}
expect_output() {
  printf '%s\n' "$out" | grep -Eq -- "$1" || fail "expected output matching /$1/ from '$last'"
}
expect_step() {  # step status [note regex]
  expect_output "^  $1 +$2( |\$)" || return 1
  [ -z "${3:-}" ] || expect_output "^  $1 +$2 +.*$3"
}

# run_check [VAR=value...] [check.sh options...]
run_check() {
  local envs=()
  while [ $# -gt 0 ] && case $1 in -*) false ;; *=*) true ;; *) false ;; esac; do
    envs+=("$1"); shift
  done
  last="check.sh $*"
  [ ${#envs[@]} = 0 ] || last="${envs[*]} $last"
  out=$(cd "$proj" && env ${envs[@]+"${envs[@]}"} "./$check_rel" "$@" 2>&1)
  status=$?
}

run_hook() {  # stdin-json
  last="stop-hook.sh <<< $1"
  out=$(cd "$proj" && printf '%s' "$1" | CLAUDE_PROJECT_DIR=$proj "./$hook_rel" 2>&1)
  status=$?
}

run_install() {  # install.sh options...
  last="install.sh $*"
  out=$("$repo/install.sh" "$@" "$proj" 2>&1)
  status=$?
}

commit_all() { git -C "$proj" add -A && git -C "$proj" commit -q -m "$1"; }

edit_file() {  # file sed-expression
  sed -e "$2" "$proj/$1" >"$proj/$1.tmp" && mv "$proj/$1.tmp" "$proj/$1"
}

# The shared CMake project: created once, then reset to its first commit before each test.
# Its build folders are kept between tests, as they would be in an agent's checkout.
use_project() {
  proj="$work/shared project"
  if [ ! -d "$proj/.git" ]; then
    mkdir -p "$proj" && cp -R "$fixture/." "$proj/" && git -C "$proj" init -q -b main || return 1
    run_install
    expect_status 0 || return 1
    commit_all "fixture" && git -C "$proj" tag base || return 1
  fi
  git -C "$proj" reset -q --hard base && git -C "$proj" clean -fdq
}

write_scenario() {  # name: replace src/scenario.cpp
  local f="$proj/src/scenario.cpp"
  case $1 in
    clean) cat >"$f" <<'EOF'
#include "scenario.hpp"

int scenario(int n) {
  const int doubled = n * 2;
  return doubled - n;
}
EOF
    ;;
    signed-overflow) cat >"$f" <<'EOF'
#include "scenario.hpp"

#include <climits>

int scenario(int n) { return INT_MAX + n; }
EOF
    ;;
    use-after-free) cat >"$f" <<'EOF'
#include "scenario.hpp"

#include <vector>

int scenario(int n) {
  std::vector<int> values{1, 2, 3};
  const int& first = values.front();
  for (int i = 0; i < 64 * n; ++i) {
    values.push_back(i);  // reallocates, so `first` dangles
  }
  return first;
}
EOF
    ;;
    out-of-bounds) cat >"$f" <<'EOF'
#include "scenario.hpp"

#include <cstddef>
#include <vector>

int scenario(int n) {
  const std::vector<int> values(3);
  return values[static_cast<std::size_t>(n) + 2];  // index 3 of 3
}
EOF
    ;;
    data-race) cat >"$f" <<'EOF'
#include "scenario.hpp"

#include <thread>

int scenario(int n) {
  int counter = 0;
  std::thread worker([&counter] {
    for (int i = 0; i < 1000; ++i) {
      ++counter;
    }
  });
  for (int i = 0; i < 1000 * n; ++i) {
    ++counter;
  }
  worker.join();
  return counter;
}
EOF
    ;;
    old-style-cast) cat >"$f" <<'EOF'
#include "scenario.hpp"

int scenario(int n) {
  const double half = n / 2.0;
  return (int)half;
}
EOF
    ;;
    reinterpret-cast) cat >"$f" <<'EOF'
#include "scenario.hpp"

#include <cstdint>

int scenario(int n) {
  const auto address = reinterpret_cast<std::uintptr_t>(&n);
  return n + static_cast<int>(address % 2U);
}
EOF
    ;;
    *) fail "unknown scenario $1"; return 1 ;;
  esac
}

# ---- tests ----------------------------------------------------------------------
test_install() {
  proj="$work/install project"
  mkdir -p "$proj/.claude" && git -C "$proj" init -q -b main || return 1
  printf '# My project\n\nKeep this line.\n' >"$proj/AGENTS.md"
  printf '# Claude notes\n' >"$proj/CLAUDE.md"
  printf '{"permissions": {"allow": ["Bash(ls)"]}}\n' >"$proj/.claude/settings.json"

  run_install --claude-hook
  expect_status 0 || return 1
  local f
  for f in "$skill_rel/SKILL.md" ".claude/skills/c-cpp-guardrails/SKILL.md" \
           .agents/c-cpp-guardrails.env .clang-tidy; do
    [ -f "$proj/$f" ] || fail "install.sh did not create $f" || return 1
  done
  [ -x "$proj/$check_rel" ] || fail "check.sh is not executable" || return 1

  local agents=$proj/AGENTS.md
  grep -q 'Keep this line.' "$agents" || fail "AGENTS.md lost the existing content" || return 1
  [ "$(grep -c "^<!-- BEGIN c-cpp-guardrails v$version: " "$agents")" = 1 ] ||
    fail "AGENTS.md needs exactly one BEGIN marker for v$version" || return 1
  [ "$(grep -c '^<!-- END c-cpp-guardrails -->' "$agents")" = 1 ] ||
    fail "AGENTS.md needs exactly one END marker" || return 1
  local p
  while IFS= read -r p; do
    [ -e "$proj/$p" ] || fail "AGENTS.md mentions $p, which does not exist" || return 1
  done <<EOF
$(grep -oE '\.agents/skills/c-cpp-guardrails/[A-Za-z0-9_./-]+' "$agents" | sed 's/[.]*$//' | sort -u)
EOF
  grep -q "$check_rel" "$agents" || fail "AGENTS.md does not mention $check_rel" || return 1

  grep -q '^# Claude notes' "$proj/CLAUDE.md" || fail "CLAUDE.md lost the existing content" || return 1
  [ "$(grep -c '^@AGENTS\.md$' "$proj/CLAUDE.md")" = 1 ] || fail "CLAUDE.md must import AGENTS.md once" || return 1
  jq -e '.permissions.allow == ["Bash(ls)"] and (.hooks.Stop | length) == 1' "$proj/.claude/settings.json" >/dev/null ||
    fail "settings.json: existing settings lost or Stop hook not added once" || return 1
  grep -qx '/build/guardrails/' "$proj/.gitignore" || fail ".gitignore does not ignore /build/guardrails/" || return 1

  # Re-running changes nothing.
  commit_all "install" || return 1
  run_install --claude-hook
  expect_status 0 || return 1
  [ -z "$(git -C "$proj" status --porcelain)" ] ||
    fail "re-running install.sh changed: $(git -C "$proj" status --porcelain | tr '\n' ' ')" || return 1

  # Local edits to the vendored skill are not overwritten without --force.
  echo "local edit" >>"$proj/$skill_rel/SKILL.md"
  run_install
  expect_status 1 || return 1
  expect_output 'uncommitted edits' || return 1
  run_install --force
  expect_status 0 || return 1
  [ -z "$(git -C "$proj" status --porcelain)" ] || fail "install.sh --force did not restore the skill"
}

test_clean_pass() {
  use_project || return 1
  write_scenario clean  # a changed file, so clang-tidy has something to check
  run_check
  expect_status 0 || return 1
  expect_step configure PASS || return 1
  expect_step guards PASS 'cutil;scenario;fixture_test' || return 1
  expect_step build PASS || return 1
  expect_step test PASS 'address;undefined' || return 1
  expect_step clang-tidy PASS '1 file' || return 1
  expect_output '^RESULT: PASS$' || return 1

  local expected=${CMAKE_GENERATOR:-} actual
  if [ -z "$expected" ]; then
    if command -v ninja >/dev/null 2>&1; then expected=Ninja; else expected="Unix Makefiles"; fi
  fi
  actual=$(sed -n 's/^CMAKE_GENERATOR:INTERNAL=//p' "$proj/build/guardrails/address-undefined/CMakeCache.txt")
  [ "$actual" = "$expected" ] || fail "expected the $expected generator, got $actual"
}

test_ubsan() {
  use_project && write_scenario signed-overflow || return 1
  run_check
  expect_status 1 || return 1
  expect_step test FAIL || return 1
  expect_output 'signed integer overflow' || return 1
  expect_output '^RESULT: FAIL'
}

test_asan() {
  use_project && write_scenario use-after-free || return 1
  run_check
  expect_status 1 || return 1
  expect_step test FAIL || return 1
  expect_output 'heap-use-after-free'
}

# Without sanitizers, only the standard library's hardening assertions catch this.
test_hardening() {
  use_project && write_scenario out-of-bounds || return 1
  run_check --sanitize none
  expect_status 1 || return 1
  expect_step test FAIL 'sanitizers: none'
}

test_tsan() {
  use_project && write_scenario data-race || return 1
  run_check --sanitize thread
  expect_status 1 || return 1
  expect_step test FAIL 'sanitizers: thread' || return 1
  expect_output 'data race'
}

test_cxx_build_error() {
  use_project && write_scenario old-style-cast || return 1
  run_check
  expect_status 1 || return 1
  expect_step build FAIL || return 1
  expect_step test SKIP || return 1
  expect_step clang-tidy SKIP || return 1
  expect_output 'scenario\.cpp:[0-9]+:[0-9]+: error: .*old-style cast'
}

test_c_build_error() {
  use_project || return 1
  cat >"$proj/src/cutil.c" <<'EOF'
#include "cutil.h"

int cutil_twice(int n) {
  long wide = 2L * n;
  return wide;
}
EOF
  run_check
  expect_status 1 || return 1
  expect_step build FAIL || return 1
  expect_output 'cutil\.c:[0-9]+:[0-9]+: error: '
}

test_tidy_findings() {
  use_project && write_scenario reinterpret-cast || return 1
  run_check
  expect_status 1 || return 1
  expect_step test PASS || return 1
  expect_step clang-tidy FAIL || return 1
  expect_output 'pro-type-reinterpret-cast' || return 1

  # Once committed, the finding is pre-existing: reported, but not a failure.
  commit_all "add a finding" || return 1
  printf '// An unrelated change.\n' >>"$proj/src/scenario.cpp"
  run_check
  expect_status 0 || return 1
  expect_step clang-tidy PASS '1 pre-existing finding' || return 1

  # Against an older base it is new again (how CI runs it).
  run_check --base HEAD~1
  expect_status 1 || return 1
  expect_step clang-tidy FAIL
}

test_guards() {
  use_project || return 1
  run_check  # leaves the guarded-target list in the CMake cache
  expect_step guards PASS || return 1

  edit_file CMakeLists.txt '/agent_guardrails(/d'
  run_check
  expect_status 0 || return 1
  expect_step guards WARN 'no target calls' || return 1
  expect_output '^RESULT: PASS with gaps' || return 1

  edit_file CMakeLists.txt '/AgentGuardrails\.cmake/d'
  run_check
  expect_status 0 || return 1
  expect_step guards WARN 'not included' || return 1
  run_check GUARDRAILS_STRICT=1
  expect_status 1
}

test_no_tests() {
  use_project && edit_file CMakeLists.txt '/add_test(/d' || return 1
  run_check
  expect_status 0 || return 1
  expect_step test WARN 'no tests' || return 1
  run_check GUARDRAILS_STRICT=1
  expect_status 1
}

test_if_changed_and_hook() {
  use_project || return 1
  run_check --if-changed
  expect_status 0 || return 1
  expect_output 'no C/C\+\+ or build changes' || return 1

  write_scenario clean
  run_check
  expect_status 0 || return 1
  run_check --if-changed
  expect_status 0 || return 1
  expect_output 'no changes since the last passing check' || return 1

  write_scenario signed-overflow
  run_hook '{"stop_hook_active": true}'
  expect_status 0 || return 1
  run_hook '{"stop_hook_active": false}'
  expect_status 2 || return 1
  expect_output 'check failed' || return 1
  expect_output 'signed integer overflow'
}

# Non-CMake projects: the build and test steps come from the settings file.
test_custom_build() {
  proj="$work/custom project"
  mkdir -p "$proj" && git -C "$proj" init -q -b main || return 1
  cat >"$proj/main.cpp" <<'EOF'
#include <climits>
#include <cstdio>

static int add(int a, int b) { return a + b; }

int main(int argc, char** /*argv*/) {
  std::printf("%d\n", add(argc, 1));
  return 0;
}
EOF
  run_install --no-claude
  expect_status 0 || return 1
  cat >>"$proj/.agents/c-cpp-guardrails.env" <<'EOF'
GUARDRAILS_BUILD_CMD='mkdir -p "$GUARDRAILS_BUILD_DIR" && ${CXX:-c++} -std=c++17 -g $GUARDRAILS_SAN_FLAGS main.cpp -o "$GUARDRAILS_BUILD_DIR/app"'
GUARDRAILS_TEST_CMD='"$GUARDRAILS_BUILD_DIR/app"'
EOF
  commit_all "custom build" || return 1

  run_check
  expect_status 0 || return 1
  expect_step build PASS 'custom command' || return 1
  expect_step test PASS || return 1
  expect_step clang-tidy SKIP 'compile_commands' || return 1

  edit_file main.cpp 's/add(argc, 1)/add(argc, INT_MAX)/'
  run_check
  expect_status 1 || return 1
  expect_step test FAIL || return 1
  expect_output 'signed integer overflow'
}

# Checks that the config names only real checks. It may disable checks that are newer
# than clang-tidy 19 (older versions ignore those names), so those warnings are allowed.
tidy_newer_checks="cppcoreguidelines-pro-bounds-avoid-unchecked-container-access"  # clang-tidy 21

test_tidy_config() {
  last="clang-tidy --verify-config"
  out=$("$tidy" --config-file="$repo/skills/c-cpp-guardrails/assets/clang-tidy.yaml" --verify-config 2>&1)
  status=$?
  local rest=$out c
  for c in $tidy_newer_checks; do
    rest=$(printf '%s\n' "$rest" | grep -vF "unknown check '$c'")
  done
  rest=$(printf '%s\n' "$rest" | grep -v -e '^No config errors detected' -e '^[[:space:]]*$')
  [ -z "$rest" ] || fail "clang-tidy --verify-config reported problems" || return 1
  [ "$status" = 0 ] || expect_output "unknown check"
}

# ---- runner -------------------------------------------------------------------------
passed=0
failed=""
for t in $selected; do
  case " $all_tests " in *" $t "*) ;; *) echo "run.sh: no test named $t (see -l)" >&2; exit 2 ;; esac
  printf '%-22s ' "$t"
  problem="" out="" last=""
  start=$SECONDS
  "test_$t"
  rc=$?
  secs=$((SECONDS - start))
  if [ $rc = 0 ] && [ -z "$problem" ]; then
    echo "ok (${secs}s)"
    passed=$((passed + 1))
  else
    echo "FAIL (${secs}s)"
    echo "    ${problem:-test_$t returned $rc}"
    if [ -n "$out" ]; then
      echo "    ---- output of '$last' ----"
      printf '%s\n' "$out" | tail -n 120 | sed 's/^/    | /'
    fi
    failed="$failed $t"
  fi
done

echo
if [ -n "$failed" ]; then
  echo "FAILED:$failed ($passed passed). Scratch projects kept in: $work"
  exit 1
fi
echo "All $passed tests passed."
if [ $keep = 1 ]; then echo "Scratch projects kept in: $work"; else rm -rf "$work"; fi
