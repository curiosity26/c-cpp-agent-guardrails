#!/usr/bin/env bash
# c-cpp-guardrails check: the definition of done for C and C++ changes.
#
# Usage: check.sh [--sanitize LIST] [--base REF] [--tidy-all] [--if-changed] [--help]
#   --sanitize LIST  sanitizers: "address;undefined" (default), "thread", or "none"
#   --base REF       what counts as "changed": diff against REF (default HEAD; in CI, e.g. origin/main)
#   --tidy-all       run clang-tidy on every translation unit; every finding counts
#   --if-changed     exit at once if no C/C++/build files changed since the last passing run
#
# Run it from anywhere inside the project. Settings: .agents/c-cpp-guardrails.env
# Steps: configure, build, test (with sanitizers), clang-tidy on changed lines.
# Exit status: 0 = all required steps passed, 1 = a step failed, 2 = could not run.

set -o pipefail

die() { echo "check.sh: $*" >&2; exit 2; }

root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$PWD
cd "$root" || die "cannot cd to $root"

env_file=.agents/c-cpp-guardrails.env
if [ -f "$env_file" ]; then
  # shellcheck disable=SC1090
  . "./$env_file" || die "failed to read $env_file"
fi

sanitize=${GUARDRAILS_SANITIZE-"address;undefined"}
base=${GUARDRAILS_DIFF_BASE:-HEAD}
tidy_all=0
if_changed=0
while [ $# -gt 0 ]; do
  case $1 in
    --sanitize) [ $# -ge 2 ] || die "--sanitize needs a value"; sanitize=$2; shift 2 ;;
    --sanitize=*) sanitize=${1#*=}; shift ;;
    --base) [ $# -ge 2 ] || die "--base needs a git ref"; base=$2; shift 2 ;;
    --base=*) base=${1#*=}; shift ;;
    --tidy-all) tidy_all=1; shift ;;
    --if-changed) if_changed=1; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done
[ "$sanitize" = none ] && sanitize=

san_csv=$(printf '%s' "$sanitize" | tr ';' ',')
san_name=$(printf '%s' "${sanitize:-nosan}" | tr ';,' '--')
build_root=${GUARDRAILS_BUILD_ROOT:-build/guardrails}
build_root=${build_root%/}
build_dir=$build_root/$san_name
log_dir=$build_dir/guardrails-logs
san_flags=
[ -n "$san_csv" ] && san_flags="-fsanitize=$san_csv -fno-omit-frame-pointer -fno-sanitize-recover=all"
export GUARDRAILS_BUILD_DIR=$build_dir GUARDRAILS_SANITIZE=$sanitize GUARDRAILS_SAN_FLAGS=$san_flags

# Sanitizer runtime options for the test step (only when not already set).
# handle_sigtrap/handle_sigill print a stack trace when a hardened standard-library
# assertion (__builtin_trap) fires, instead of a bare "Trace/BPT trap".
export ASAN_OPTIONS=${ASAN_OPTIONS:-detect_stack_use_after_return=1:strict_string_checks=1:handle_sigtrap=1:handle_sigill=1}
export UBSAN_OPTIONS=${UBSAN_OPTIONS:-print_stacktrace=1:halt_on_error=1:handle_sigtrap=1:handle_sigill=1}
export TSAN_OPTIONS=${TSAN_OPTIONS:-second_deadlock_stack=1}

jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)

source_specs=('*.c' '*.cc' '*.cpp' '*.cxx' '*.c++' '*.m' '*.mm')
header_specs=('*.h' '*.hh' '*.hpp' '*.hxx' '*.h++' '*.ipp' '*.inl' '*.tpp')
build_specs=('CMakeLists.txt' '*.cmake' 'meson.build' 'Makefile' '.clang-tidy' "$env_file")

in_git=0
has_base=0
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  in_git=1
  git rev-parse --verify --quiet "$base^{commit}" >/dev/null && has_base=1
  # A fresh repository has no HEAD yet (everything counts as changed). Any other bad ref is an error.
  [ $has_base = 1 ] || [ "$base" = HEAD ] || die "unknown git ref for --base: $base"
fi

# Changed (vs the diff base) and untracked files matching the given pathspecs, one per line.
changed_files() {
  [ $in_git = 1 ] || return 0
  {
    if [ $has_base = 1 ]; then
      git diff --name-only --diff-filter=ACMR "$base" -- "$@"
    else
      git ls-files --cached -- "$@"
    fi
    git ls-files --others --exclude-standard -- "$@"
  } 2>/dev/null | grep -v -e "^$build_root/" -e '/_deps/' | sort -u
}

untracked_files() {
  [ $in_git = 1 ] || return 0
  git ls-files --others --exclude-standard -- "$@" 2>/dev/null | grep -v -e "^$build_root/" -e '/_deps/'
}

# Fingerprint of the current C/C++/build changes, so --if-changed can skip repeat runs.
change_stamp() {
  {
    printf 'sanitize=%s base=%s\n' "$sanitize" "$base"
    [ $has_base = 1 ] && git diff --binary "$base" -- "${source_specs[@]}" "${header_specs[@]}" "${build_specs[@]}"
    untracked_files "${source_specs[@]}" "${header_specs[@]}" "${build_specs[@]}" |
      while IFS= read -r f; do printf '%s\n' "$f"; cat "$f"; done
  } 2>/dev/null | git hash-object --stdin
}

stamp_file=$build_dir/.guardrails-last-pass
if [ $if_changed = 1 ] && [ $in_git = 1 ]; then
  if [ -z "$(changed_files "${source_specs[@]}" "${header_specs[@]}" "${build_specs[@]}")" ] &&
     { [ $has_base = 0 ] || git diff --quiet "$base" -- "${source_specs[@]}" "${header_specs[@]}" "${build_specs[@]}"; }; then
    echo "c-cpp-guardrails: no C/C++ or build changes since $base; nothing to check."
    exit 0
  fi
  if [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$(change_stamp)" ]; then
    echo "c-cpp-guardrails: no changes since the last passing check."
    exit 0
  fi
fi

mkdir -p "$log_dir" || die "cannot create $log_dir"

# ---- result bookkeeping -----------------------------------------------------
results=""
failures=""
overall=0
record() {  # step status note [log]
  results="$results$1|$2|$3
"
  case $2 in
    FAIL)
      overall=1
      failures="$failures$1|${4:-}
" ;;
    SKIP|WARN)
      [ "${GUARDRAILS_STRICT:-0}" = 1 ] && overall=1 ;;
  esac
}

run_logged() {  # log command...
  local log=$1; shift
  printf '$ %s\n' "$*" >"$log"
  # The braces send the shell's own "Abort trap" notices to the log too.
  { "$@"; } >>"$log" 2>&1
}

# ---- configure + build ------------------------------------------------------
db_dir=${GUARDRAILS_COMPILE_DB_DIR:-$build_dir}
custom=0
[ -n "${GUARDRAILS_BUILD_CMD:-}" ] && custom=1
cmake_src=${GUARDRAILS_CMAKE_SOURCE_DIR:-.}
built=0

if [ $custom = 1 ]; then
  configured=1
  if [ -n "${GUARDRAILS_CONFIGURE_CMD:-}" ]; then
    if run_logged "$log_dir/configure.log" bash -c "$GUARDRAILS_CONFIGURE_CMD"; then
      record configure PASS "custom command" "$log_dir/configure.log"
    else
      record configure FAIL "custom command" "$log_dir/configure.log"; configured=0
    fi
  fi
  if [ $configured = 1 ]; then
    if run_logged "$log_dir/build.log" bash -c "$GUARDRAILS_BUILD_CMD"; then
      record build PASS "custom command" "$log_dir/build.log"; built=1
    else
      record build FAIL "custom command" "$log_dir/build.log"
    fi
  fi
elif [ -f "$cmake_src/CMakeLists.txt" ]; then
  command -v cmake >/dev/null 2>&1 ||
    die "cmake not found. Install CMake 3.19+, or set GUARDRAILS_BUILD_CMD in $env_file"
  # -U drops the guarded-target list left in the cache by an earlier configure, so the
  # "guards" step only passes if AgentGuardrails.cmake is still included.
  cfg=(cmake -S "$cmake_src" -B "$build_dir" -DCMAKE_BUILD_TYPE=Debug -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
       -UAGENT_GUARDRAILS_TARGETS)
  # Prefer Ninja for a new build folder, unless the user picked a generator with CMAKE_GENERATOR.
  if [ ! -f "$build_dir/CMakeCache.txt" ] && [ -z "${CMAKE_GENERATOR:-}" ] && command -v ninja >/dev/null 2>&1; then
    cfg+=(-G Ninja)
  fi
  cfg+=("-DCMAKE_C_FLAGS=$san_flags" "-DCMAKE_CXX_FLAGS=$san_flags")
  link_flags=
  [ -n "$san_csv" ] && link_flags="-fsanitize=$san_csv"
  cfg+=("-DCMAKE_EXE_LINKER_FLAGS=$link_flags" "-DCMAKE_SHARED_LINKER_FLAGS=$link_flags" "-DCMAKE_MODULE_LINKER_FLAGS=$link_flags")
  # shellcheck disable=SC2206
  [ -n "${GUARDRAILS_CMAKE_ARGS:-}" ] && cfg+=($GUARDRAILS_CMAKE_ARGS)

  if run_logged "$log_dir/configure.log" "${cfg[@]}"; then
    record configure PASS "cmake, Debug" "$log_dir/configure.log"
    cache_line=$(grep '^AGENT_GUARDRAILS_TARGETS:INTERNAL=' "$build_dir/CMakeCache.txt" 2>/dev/null)
    if [ -z "$cache_line" ]; then
      record guards WARN "AgentGuardrails.cmake not included: warnings are NOT errors"
    elif [ "$cache_line" = "AGENT_GUARDRAILS_TARGETS:INTERNAL=" ]; then
      record guards WARN "no target calls agent_guardrails(): warnings are NOT errors"
    else
      record guards PASS "warnings are errors on: ${cache_line#*=}"
    fi
    if run_logged "$log_dir/build.log" cmake --build "$build_dir" --parallel "$jobs"; then
      record build PASS "" "$log_dir/build.log"; built=1
    else
      record build FAIL "" "$log_dir/build.log"
    fi
  else
    record configure FAIL "" "$log_dir/configure.log"
  fi
else
  die "no CMakeLists.txt in $cmake_src. Set GUARDRAILS_CMAKE_SOURCE_DIR, or GUARDRAILS_BUILD_CMD for other build systems, in $env_file"
fi

# ---- tests ------------------------------------------------------------------
if [ $built = 1 ]; then
  test_log=$log_dir/test.log
  if [ -n "${GUARDRAILS_TEST_CMD:-}" ]; then
    if run_logged "$test_log" bash -c "$GUARDRAILS_TEST_CMD"; then
      record test PASS "sanitizers: ${sanitize:-none}" "$test_log"
    else
      record test FAIL "sanitizers: ${sanitize:-none}" "$test_log"
    fi
  elif [ $custom = 0 ] && [ -f "$build_dir/CTestTestfile.cmake" ]; then
    (cd "$build_dir" && run_logged guardrails-logs/test.log ctest --output-on-failure --parallel "$jobs")
    test_status=$?
    if grep -q 'No tests were found' "$test_log"; then
      record test WARN "no tests are registered (add_test)" "$test_log"
    elif [ $test_status = 0 ]; then
      record test PASS "sanitizers: ${sanitize:-none}" "$test_log"
    else
      record test FAIL "sanitizers: ${sanitize:-none}" "$test_log"
    fi
  else
    record test SKIP "no tests found (enable_testing/add_test, or GUARDRAILS_TEST_CMD)"
  fi
else
  record test SKIP "not run: the build did not succeed"
fi

# ---- clang-tidy -------------------------------------------------------------
# The first clang-tidy that is version 19 or newer (older ones can't read the config).
find_clang_tidy() {
  if [ -n "${GUARDRAILS_CLANG_TIDY:-}" ]; then echo "$GUARDRAILS_CLANG_TIDY"; return; fi
  local c path major
  for c in clang-tidy clang-tidy-25 clang-tidy-24 clang-tidy-23 clang-tidy-22 clang-tidy-21 clang-tidy-20 \
           clang-tidy-19 /opt/homebrew/opt/llvm/bin/clang-tidy /usr/local/opt/llvm/bin/clang-tidy; do
    path=$(command -v "$c" 2>/dev/null) || continue
    major=$("$path" --version 2>/dev/null | sed -n 's/.*LLVM version \([0-9][0-9]*\).*/\1/p' | head -n 1)
    if [ "${major:-0}" -ge 19 ]; then echo "$path"; return; fi
  done
}

# Changed line ranges as "path<TAB>first<TAB>last", relative to the project root.
changed_ranges() {
  [ $in_git = 1 ] || return 0
  if [ $has_base = 1 ]; then
    git diff -U0 --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ "$base" -- \
        "${source_specs[@]}" "${header_specs[@]}" 2>/dev/null | awk '
      /^\+\+\+ / { f = substr($0, 7); next }
      /^@@ / {
        n = split($3, p, ","); start = substr(p[1], 2) + 0
        count = (n > 1) ? p[2] + 0 : 1
        if (count > 0) printf "%s\t%d\t%d\n", f, start, start + count - 1
      }'
    untracked_files "${source_specs[@]}" "${header_specs[@]}" | awk '{ printf "%s\t1\t2147483647\n", $0 }'
  else
    changed_files "${source_specs[@]}" "${header_specs[@]}" | awk '{ printf "%s\t1\t2147483647\n", $0 }'
  fi
}

tidy_bin=$(find_clang_tidy)
db=$db_dir/compile_commands.json
if [ $built = 0 ]; then
  record clang-tidy SKIP "not run: the build did not succeed"
elif [ -z "$tidy_bin" ]; then
  record clang-tidy SKIP "clang-tidy 19+ not found (set GUARDRAILS_CLANG_TIDY): lint NOT verified"
elif [ ! -f "$db" ]; then
  record clang-tidy SKIP "no compile_commands.json in $db_dir: lint NOT verified"
elif [ $in_git = 0 ] && [ $tidy_all = 0 ]; then
  record clang-tidy SKIP "not a git repository, so changes are unknown (use --tidy-all)"
else
  # The project's own translation units in the compilation database, relative to the root.
  db_entries() {
    if command -v python3 >/dev/null 2>&1; then
      python3 -I -c 'import json, os, sys
for e in json.load(open(sys.argv[1])):
    print(os.path.normpath(os.path.join(e.get("directory", ""), e["file"])))' "$db"
    else
      sed -n 's/^[[:space:]]*"file":[[:space:]]*"\(.*\)",\{0,1\}[[:space:]]*$/\1/p' "$db"
    fi
  }
  own_tus=$(db_entries | awk -v root="$root/" -v br="$build_root/" '
      index($0, root) == 1 {
        rel = substr($0, length(root) + 1)
        if (index(rel, br) != 1 && rel !~ /(^|\/)_deps\//) print rel
      }' | sort -u)
  tus=""
  if [ $tidy_all = 1 ]; then
    tus=$own_tus
  else
    candidates=$(changed_files "${source_specs[@]}")
    # Translation units that mention a changed header by file name.
    while IFS= read -r h; do
      [ -n "$h" ] || continue
      header_name=$(basename "$h")
      while IFS= read -r f; do
        [ -n "$f" ] && grep -qF "$header_name" "$f" 2>/dev/null && candidates="$candidates
$f"
      done <<EOF
$own_tus
EOF
    done <<EOF
$(changed_files "${header_specs[@]}")
EOF
    not_in_db=""
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if printf '%s\n' "$own_tus" | grep -qxF "$f"; then
        tus="$tus
$f"
      else
        not_in_db="$not_in_db $f"
      fi
    done <<EOF
$(printf '%s\n' "$candidates" | sort -u)
EOF
    tus=$(printf '%s\n' "$tus" | sed '/^$/d' | sort -u)
    [ -n "$not_in_db" ] && record files WARN "changed sources not built by any target:$not_in_db"
  fi

  if [ -z "$tus" ]; then
    record clang-tidy PASS "no changed translation units"
  else
    tidy_log=$log_dir/clang-tidy.log
    tu_args=()
    while IFS= read -r f; do [ -n "$f" ] && tu_args+=("$root/$f"); done <<EOF
$tus
EOF
    tidy_extra=(--extra-arg=-Wno-unknown-warning-option)
    # CMake 4 no longer records the macOS SDK. Non-Apple clang-tidy builds then can't find system headers.
    if [ "$(uname -s)" = Darwin ] && ! grep -q -e '-isysroot' "$db" && command -v xcrun >/dev/null 2>&1; then
      sdk=$(xcrun --show-sdk-path 2>/dev/null) && [ -n "$sdk" ] && tidy_extra+=("--extra-arg=-isysroot$sdk")
    fi
    run_logged "$tidy_log" "$tidy_bin" -p "$db_dir" --quiet "${tidy_extra[@]}" "${tu_args[@]}"

    ranges=$log_dir/changed-ranges.tsv
    if [ $tidy_all = 1 ]; then : >"$ranges"; else changed_ranges >"$ranges"; fi
    new_file=$log_dir/clang-tidy-new.txt
    # Split findings into new (on changed lines) and pre-existing.
    : >"$new_file"
    counts=$(awk -F'\t' -v root="$root/" -v all="$tidy_all" -v newf="$new_file" '
      FILENAME == ARGV[1] { r[$1] = r[$1] " " $2 ":" $3; next }
      {
        kind = ""; i = index($0, ": error: ")
        if (i) kind = "error"; else { i = index($0, ": warning: "); if (i) kind = "warning" }
        if (kind == "" || seen[$0]++) next
        loc = substr($0, 1, i - 1); n = split(loc, part, ":")
        if (n < 3) next
        line = part[n - 1] + 0
        path = substr(loc, 1, length(loc) - length(part[n]) - length(part[n - 1]) - 2)
        rel = (index(path, root) == 1) ? substr(path, length(root) + 1) : path
        if ($0 ~ /\[clang-diagnostic-error\]/) { tool++; print > newf; next }
        hit = (all == 1)
        if (!hit && (rel in r)) {
          m = split(r[rel], spans, " ")
          for (k = 1; k <= m; k++) { split(spans[k], ab, ":"); if (line >= ab[1] && line <= ab[2]) { hit = 1; break } }
        }
        if (hit) { print > newf; if (kind == "error") err++; else warn++ } else old++
      }
      END { printf "%d %d %d %d\n", err, warn, old, tool }
    ' "$ranges" "$tidy_log")
    # shellcheck disable=SC2086
    set -- $counts
    t_err=${1:-0}; t_warn=${2:-0}; t_old=${3:-0}; t_tool=${4:-0}
    note="${#tu_args[@]} file(s)"
    [ "$t_old" -gt 0 ] && note="$note; $t_old pre-existing finding(s) on unchanged lines"
    if [ "$t_err" -gt 0 ]; then
      record clang-tidy FAIL "$t_err error(s), $t_warn warning(s) on changed lines; $note" "$new_file"
    elif [ "$t_tool" -gt 0 ]; then
      record clang-tidy WARN "clang-tidy could not compile some files ($t_tool error(s)); $note" "$tidy_log"
    elif [ "$t_warn" -gt 0 ]; then
      record clang-tidy WARN "$t_warn warning(s) on changed lines: review them; $note" "$new_file"
    else
      record clang-tidy PASS "$note"
    fi
  fi
fi

# ---- summary ----------------------------------------------------------------
echo
echo "c-cpp-guardrails check (sanitizers: ${sanitize:-none}; logs: $log_dir)"
printf '%s' "$results" | while IFS='|' read -r step status note; do
  printf '  %-11s %-5s %s\n' "$step" "$status" "$note"
done

while IFS='|' read -r step log; do
  [ -n "$log" ] && [ -f "$log" ] || continue
  echo
  case $step in
    configure|build)
      echo "---- $step: first error ($log) ----"
      first=$(grep -n -m1 -E ': (fatal )?error:' "$log" | cut -d: -f1)
      [ -n "$first" ] || first=$(grep -n -m1 -E 'CMake Error|error:|Error ' "$log" | cut -d: -f1)
      if [ -n "$first" ]; then
        start=$((first > 5 ? first - 5 : 1))
        sed -n "${start},$((first + 40))p" "$log"
      else
        tail -n 40 "$log"
      fi ;;
    clang-tidy)
      echo "---- clang-tidy findings on changed lines ($log) ----"
      head -n 60 "$log" ;;
    *)
      echo "---- $step: last lines ($log) ----"
      tail -n 80 "$log" ;;
  esac
done <<EOF
$failures
EOF

echo
if [ $overall = 0 ]; then
  if printf '%s' "$results" | grep -q -e '|SKIP|' -e '|WARN|'; then
    echo "RESULT: PASS with gaps. Report every SKIP and WARN above to the user: those parts are NOT verified."
  else
    echo "RESULT: PASS"
  fi
  [ $in_git = 1 ] && change_stamp >"$stamp_file"
  exit 0
fi
echo "RESULT: FAIL. Fix the cause; do not suppress or weaken the check. See references/diagnostics.md."
exit 1
