#!/usr/bin/env bash
# Install or update c-cpp-guardrails in a project. Safe to re-run: it updates in place.
#
# Usage: install.sh [options] <project-dir>
#   --no-claude     skip the Claude Code adapter (CLAUDE.md import and .claude/skills link)
#   --claude-hook   also add a Claude Code Stop hook that runs the check before Claude finishes
#   --copy          copy the skill into .claude/skills instead of symlinking it (for Windows)
#   --force         replace the vendored skill even if it has uncommitted local edits
#   -h, --help      show this help
#
# What it writes into the project:
#   .agents/skills/c-cpp-guardrails/   the skill (replaced on every run)
#   AGENTS.md                          core rules, between BEGIN/END markers (replaced on every run)
#   .agents/c-cpp-guardrails.env       project settings (created once, never overwritten)
#   .clang-tidy                        created only if missing
#   .gitignore                         adds /build/guardrails/ if it isn't already ignored
#   CLAUDE.md, .claude/skills/...      Claude Code adapter (unless --no-claude)
#   .claude/settings.json              Stop hook (only with --claude-hook)

set -eu

name=c-cpp-guardrails
die() { echo "install.sh: $*" >&2; exit 1; }
say() { printf '  %-10s %s\n' "$1" "$2"; }

claude=1 hook=0 copy=0 force=0 project=
while [ $# -gt 0 ]; do
  case $1 in
    --no-claude) claude=0 ;;
    --claude-hook) hook=1 ;;
    --copy) copy=1 ;;
    --force) force=1 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) [ -z "$project" ] || die "only one project directory, please"; project=$1 ;;
  esac
  shift
done
[ -n "$project" ] || die "usage: install.sh [options] <project-dir>"
[ -d "$project" ] || die "not a directory: $project"
[ $hook = 1 ] && [ $claude = 0 ] && die "--claude-hook needs the Claude adapter (drop --no-claude)"

here=$(cd "$(dirname "$0")" && pwd)
src=$here/skills/$name
[ -f "$src/SKILL.md" ] || die "can't find $src/SKILL.md"
version=$(tr -d '[:space:]' <"$here/VERSION")
proj=$(cd "$project" && pwd)
dest=$proj/.agents/skills/$name
in_git=0
git -C "$proj" rev-parse --is-inside-work-tree >/dev/null 2>&1 && in_git=1

echo "Installing $name v$version into $proj"

# ---- the skill --------------------------------------------------------------
if [ -d "$dest" ] && [ $force = 0 ] && [ $in_git = 1 ]; then
  edits=$(git -C "$proj" status --porcelain -- ".agents/skills/$name" | grep -v '^??' || true)
  [ -z "$edits" ] || die ".agents/skills/$name has uncommitted edits. Commit or discard them, or pass --force.
Project-specific changes belong in .agents/$name.env or in AGENTS.md outside the managed block."
fi
rm -rf "$dest"
mkdir -p "$dest"
cp -R "$src/." "$dest/"
chmod +x "$dest"/scripts/*.sh
say skill ".agents/skills/$name/"

# ---- AGENTS.md block --------------------------------------------------------
block=$(mktemp)
trap 'rm -f "$block"' EXIT
{
  echo "<!-- BEGIN $name v$version: managed by install.sh; edits inside this block are overwritten -->"
  echo "## C and C++"
  echo
  echo "Follow these rules for every C or C++ change. They come from the \`$name\` skill in \`.agents/skills/$name/\`."
  # Drop the title and intro, demote headings, and make skill-relative paths project-relative.
  sed -e '1d' -e '/^These rules apply to every C or C++ change/d' -e 's/^## /### /' \
      -e "s#\`references/#\`.agents/skills/$name/references/#g" \
      -e "s#^    scripts/check\.sh#    .agents/skills/$name/scripts/check.sh#" \
    "$src/references/core-rules.md" | cat -s
  echo
  echo "<!-- END $name -->"
} >"$block"

agents=$proj/AGENTS.md
if [ -f "$agents" ] && grep -q "^<!-- BEGIN $name " "$agents"; then
  grep -q "^<!-- END $name -->" "$agents" ||
    die "AGENTS.md has a BEGIN $name marker but no END marker. Fix it by hand, then re-run."
  awk -v begin="<!-- BEGIN $name " -v end="<!-- END $name -->" -v blk="$block" '
    index($0, begin) == 1 { while ((getline l < blk) > 0) print l; skip = 1; next }
    skip && index($0, end) == 1 { skip = 0; next }
    !skip { print }' "$agents" >"$agents.tmp"
  mv "$agents.tmp" "$agents"
  say AGENTS.md "rules block updated"
elif [ -f "$agents" ]; then
  [ -n "$(tail -c 1 "$agents")" ] && echo >>"$agents"
  { echo; cat "$block"; } >>"$agents"
  say AGENTS.md "rules block appended"
else
  { echo "# Agent instructions"; echo; cat "$block"; } >"$agents"
  say AGENTS.md "created"
fi

# ---- project settings, .clang-tidy, .gitignore ------------------------------
env_file=$proj/.agents/$name.env
if [ -f "$env_file" ]; then
  say settings ".agents/$name.env kept"
else
  cp "$src/assets/$name.env.example" "$env_file"
  say settings ".agents/$name.env created"
fi

if [ -f "$proj/.clang-tidy" ]; then
  say clang-tidy "kept the existing .clang-tidy (compare with .agents/skills/$name/assets/clang-tidy.yaml)"
else
  cp "$src/assets/clang-tidy.yaml" "$proj/.clang-tidy"
  say clang-tidy ".clang-tidy created"
fi

if [ $in_git = 1 ] && ! git -C "$proj" check-ignore -q build/guardrails/x 2>/dev/null; then
  gitignore=$proj/.gitignore
  [ -f "$gitignore" ] && [ -n "$(tail -c 1 "$gitignore")" ] && echo >>"$gitignore"
  printf '# c-cpp-guardrails check builds\n/build/guardrails/\n' >>"$gitignore"
  say gitignore "added /build/guardrails/"
fi

# ---- Claude Code adapter ----------------------------------------------------
if [ $claude = 1 ]; then
  link=$proj/.claude/skills/$name
  mkdir -p "$proj/.claude/skills"
  rm -rf "$link"
  if [ $copy = 1 ]; then
    cp -R "$dest" "$link"
    say claude ".claude/skills/$name/ (copy)"
  else
    ln -s "../../.agents/skills/$name" "$link"
    say claude ".claude/skills/$name -> .agents/skills/$name"
  fi

  claude_md=$proj/CLAUDE.md
  if [ ! -f "$claude_md" ]; then
    printf '@AGENTS.md\n' >"$claude_md"
    say claude "CLAUDE.md created (imports AGENTS.md)"
  elif ! grep -q '^@AGENTS\.md' "$claude_md"; then
    [ -n "$(tail -c 1 "$claude_md")" ] && echo >>"$claude_md"
    printf '\n@AGENTS.md\n' >>"$claude_md"
    say claude "CLAUDE.md now imports AGENTS.md"
  fi

  if [ $hook = 1 ]; then
    settings=$proj/.claude/settings.json
    cmd="\"\$CLAUDE_PROJECT_DIR\"/.agents/skills/$name/scripts/stop-hook.sh"
    if [ -f "$settings" ] && grep -q "$name/scripts/stop-hook.sh" "$settings"; then
      say hook "Stop hook already registered"
    elif command -v jq >/dev/null 2>&1; then
      current='{}'
      [ -f "$settings" ] && current=$(cat "$settings")
      printf '%s' "$current" | jq --arg cmd "$cmd" \
        '.hooks.Stop = ((.hooks.Stop // []) + [{"hooks": [{"type": "command", "command": $cmd, "timeout": 900}]}])' \
        >"$settings.tmp" || die "couldn't update $settings (is it valid JSON?)"
      mv "$settings.tmp" "$settings"
      say hook "Stop hook added to .claude/settings.json"
    else
      say hook "jq not found. Add this to .claude/settings.json yourself:"
      printf '    {"hooks": {"Stop": [{"hooks": [{"type": "command", "timeout": 900, "command": "%s"}]}]}}\n' \
        "$(printf '%s' "$cmd" | sed 's/"/\\"/g')"
    fi
  fi
fi

# ---- next steps -------------------------------------------------------------
cat <<EOF

Done. Next steps:
  1. For CMake projects, add this right after project() in the top-level CMakeLists.txt:
       include(\${PROJECT_SOURCE_DIR}/.agents/skills/$name/assets/cmake/AgentGuardrails.cmake)
     and call agent_guardrails(<your targets>) after defining them.
     (Other build systems: set the GUARDRAILS_*_CMD commands in .agents/$name.env.)
  2. Run the check once yourself: .agents/skills/$name/scripts/check.sh
  3. Commit the new and changed files so every agent and teammate gets them.
EOF
