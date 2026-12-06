# c-cpp-agent-guardrails

Guidelines and guardrails that help AI coding agents write correct C and C++. They work with any agent that reads `AGENTS.md` or [Agent Skills](https://agentskills.io/specification): Claude Code, Codex, Copilot, Cursor, Gemini CLI, and others.

The core problem: C and C++ compilers accept a lot of wrong code, and agents treat every diagnostic as an obstacle to remove. The quickest way to make an error go away (a cast, a suppression, `shared_ptr`) is often the change that adds undefined behavior. This package tells agents how to respond to the toolchain, and gives them a check that can catch it when they don't.

## Three layers

| Layer | What | Why |
|---|---|---|
| **Always-on rules** | A short block in the project's `AGENTS.md` | The rules that must never be missed: don't silence diagnostics, ownership and lifetimes, conversions, and what "done" means. Kept short because agents load it on every task. |
| **On-demand reference** | The `c-cpp-guardrails` Agent Skill: `SKILL.md` and `references/` | Background and examples (diagnostics, ownership, conversions, traps, C), loaded only when relevant so they don't use up context. Agents without skill support can still read the files by path. |
| **Enforcement** | `scripts/check.sh`, a CMake module, `.clang-tidy`, and an optional Claude Code Stop hook | Agents learn from feedback. A failing check works where a rule the agent forgot doesn't. |

## Layout

```
install.sh                    installs or updates the package in a project
VERSION
skills/c-cpp-guardrails/      the Agent Skill, vendored into each project as-is
  SKILL.md
  references/                 core-rules, diagnostics, ownership, conversions, traps, c
  scripts/check.sh            the definition of done
  scripts/stop-hook.sh        Claude Code Stop hook
  assets/cmake/AgentGuardrails.cmake
  assets/clang-tidy.yaml
  assets/c-cpp-guardrails.env.example
```

`skills/c-cpp-guardrails/references/core-rules.md` is the single source for the always-on rules. `install.sh` copies it into `AGENTS.md`.

## Install into a project

```bash
git clone https://github.com/curiosity26/c-cpp-agent-guardrails.git ~/src/c-cpp-agent-guardrails
```

```bash
~/src/c-cpp-agent-guardrails/install.sh path/to/project
```

| Option | Effect |
|---|---|
| `--claude-hook` | Also registers a Claude Code Stop hook that runs the check before Claude finishes (needs `jq`, otherwise it prints the snippet) |
| `--no-claude` | Skip the Claude Code adapter |
| `--copy` | Copy the skill into `.claude/skills` instead of symlinking it (for Windows) |
| `--force` | Replace the vendored skill even if it has local edits |

What it writes:

| Path | Behavior on re-run |
|---|---|
| `.agents/skills/c-cpp-guardrails/` | Replaced. Refuses if you have uncommitted edits there. |
| `AGENTS.md` | Only the block between `BEGIN`/`END c-cpp-guardrails` markers is replaced. Your other content stays. |
| `.agents/c-cpp-guardrails.env` | Created once, never overwritten. Project settings live here. |
| `.clang-tidy` | Created only if missing |
| `.gitignore` | Adds `/build/guardrails/` if that path isn't already ignored |
| `CLAUDE.md` | Adds `@AGENTS.md` if it isn't already there |
| `.claude/skills/c-cpp-guardrails` | Symlink to the vendored skill |
| `.claude/settings.json` | Stop hook, with `--claude-hook` only. Existing settings are merged, not replaced. |

For CMake projects, add this right after `project()`:

```cmake
include(${PROJECT_SOURCE_DIR}/.agents/skills/c-cpp-guardrails/assets/cmake/AgentGuardrails.cmake)
# ... after defining your targets:
agent_guardrails(mylib myapp mytests)   # your own targets only, never third-party ones
```

Then commit everything. The package is **vendored** on purpose: every agent, teammate, and CI run sees the same version, with no network access and no per-machine setup. The version is recorded in the `AGENTS.md` marker.

## Updating

Pull this repo and run `install.sh` on the project again. The skill folder and the `AGENTS.md` block are replaced. Your settings file, `.clang-tidy`, `CLAUDE.md`, and the rest of `AGENTS.md` are left alone. Project-specific rules belong in `AGENTS.md` outside the managed block. Org-wide changes belong in your fork of this repo: bump `VERSION` and `metadata.version` in `SKILL.md`.

## How each agent picks it up

| Agent | Always-on rules | Skill |
|---|---|---|
| Claude Code | `CLAUDE.md` imports `AGENTS.md` (added by the installer). Recent versions also read `AGENTS.md` when there is no `CLAUDE.md`. | `.claude/skills/` symlink (added by the installer) |
| OpenAI Codex | `AGENTS.md` | `.agents/skills/` |
| GitHub Copilot | `AGENTS.md` | `.agents/skills/` (also `.github/skills/` and `.claude/skills/`) |
| Cursor | `AGENTS.md` | Check your version's docs (`.agents/skills/` or `.cursor/skills/`) |
| Gemini CLI | Add `AGENTS.md` to `context.fileName` in `.gemini/settings.json` | `.agents/skills/` |
| Anything else | Point it at `AGENTS.md` | The rules name the reference files by path, so any agent can read them |

Skill discovery paths still differ between agents and versions. Check each vendor's documentation if a skill isn't picked up.

## The check

```bash
.agents/skills/c-cpp-guardrails/scripts/check.sh                     # ASan + UBSan
.agents/skills/c-cpp-guardrails/scripts/check.sh --sanitize thread   # TSan, for concurrency changes
.agents/skills/c-cpp-guardrails/scripts/check.sh --base origin/main  # in CI: "changed" means vs main
```

The steps:

1. **Configure and build** in `build/guardrails/<sanitizers>/`, Debug, with sanitizer flags on every target and `-fno-sanitize-recover=all` so UB fails instead of warning. A `guards` line reports whether `agent_guardrails()` is in use, which means warnings are errors.
2. **Test** with CTest, or `GUARDRAILS_TEST_CMD`. Sanitizer options make hardened standard-library traps print a stack trace.
3. **Run clang-tidy** on changed translation units (plus the ones that include changed headers). Only findings **on changed lines** count. Pre-existing ones are counted but don't fail, so agents aren't pushed into rewriting unrelated code.
4. **Print a summary**: PASS, FAIL, SKIP, or WARN for each step, the first compiler error or last test output for each failure, and an exit status of 0, 1, or 2.

SKIP and WARN mean "not verified". The rules tell agents to report them to the user verbatim. In CI, set `GUARDRAILS_STRICT=1` so they fail the run.

Non-CMake builds (Meson, Make, Bazel, scripts): set `GUARDRAILS_CONFIGURE_CMD`, `GUARDRAILS_BUILD_CMD`, and `GUARDRAILS_TEST_CMD` in `.agents/c-cpp-guardrails.env`. The template has a Meson example. clang-tidy needs a `compile_commands.json`.

Requirements: bash, git, a Clang or GCC toolchain with sanitizers, CMake 3.19+ for CMake projects, and clang-tidy 19+ (found automatically, including Homebrew's `llvm`). Python 3 is optional; it's used to read `compile_commands.json` robustly.

## Claude Code Stop hook

With `--claude-hook`, Claude runs `check.sh --if-changed` before it finishes a turn. If no C/C++ or build files changed, or nothing changed since the last passing run, it exits immediately. On failure it blocks once and sends Claude the summary. If the check still fails after that, Claude has to report it rather than loop. The timeout is 900 seconds. Other agents with stop hooks can call `scripts/stop-hook.sh` or `check.sh` the same way.

## Status

Tested on macOS (Apple clang 21, Homebrew clang-tidy 23, CMake 4.5) with a CMake project (C and C++ targets) and with a non-CMake project, in paths containing spaces:

- The sanitizers caught signed overflow, a use-after-free through a reference into a vector, and a data race.
- libc++ hardening caught an out-of-bounds `operator[]`, with a stack trace under ASan.
- clang-tidy flagged a new `reinterpret_cast` while ignoring pre-existing findings, both against HEAD and with `--base`.
- The CMake module applied the right warnings per language (`-Wold-style-cast` for C++, `-Wstrict-prototypes` for C), plus `-Werror`, hardening (not in Release), and sanitizers. `AGENT_GUARDRAILS_WERROR=OFF` and `AGENT_GUARDRAILS_SANITIZE` work, and INTERFACE targets are skipped with a warning.
- The `guards` step warns when the module isn't included, or when no target calls `agent_guardrails()`.
- Projects without tests get WARN, which fails under `GUARDRAILS_STRICT=1`.
- Build failures show the first compiler error.
- `--if-changed` and the Stop hook behave as described.
- Installer re-runs are idempotent and merge with existing `AGENTS.md`, `CLAUDE.md`, and `settings.json`.

**Not yet tested**: GCC/libstdc++ on Linux, MSVC, and the Ninja generator.

## License

MIT. See [LICENSE](LICENSE).
