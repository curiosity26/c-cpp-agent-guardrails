---
name: c-cpp-guardrails
description: Rules, references, and a verification script for writing, fixing, or reviewing C and C++ code safely. Covers responding to compiler, linker, sanitizer, and clang-tidy errors without suppressing them; memory ownership and lifetimes; casts and integer conversions; and undefined-behavior traps. Use whenever you edit .c, .h, .cc, .cpp, .hpp, or similar files, when a C/C++ build, test, or sanitizer run fails, or when reviewing C/C++ changes.
compatibility: scripts/check.sh needs bash and git. Full checks need CMake 3.19+ (or custom build commands), a Clang or GCC toolchain with sanitizers, and clang-tidy 19+.
metadata:
  version: "0.1.0"
---

# C/C++ guardrails

C and C++ compilers accept a lot of wrong code. The quickest way to make a diagnostic disappear is often the change that adds undefined behavior, and nothing in a single task shows you that. This skill gives you the rules, the background, and a check that can tell you when you're done.

## Workflow

1. **Before editing**, find the project's language standard, compilers, and dependencies (`CMakeLists.txt`, `compile_commands.json`, `.agents/c-cpp-guardrails.env`). Don't use anything newer.
2. **While editing**, follow [the core rules](references/core-rules.md). If the project's `AGENTS.md` already contains the `c-cpp-guardrails` block, you have already read them.
3. **When a build, test, sanitizer, or clang-tidy run fails**, read [diagnostics](references/diagnostics.md) before you change code to make the error go away.
4. **Before saying you're done**, run `scripts/check.sh` from the project root (the path is relative to this skill folder). Add `--sanitize thread` if you touched concurrency. Report every step's status exactly as printed, including SKIP and WARN.

## References

Load these when the situation calls for them:

| File | Read when |
|---|---|
| [references/core-rules.md](references/core-rules.md) | Always, unless the project's AGENTS.md already includes it |
| [references/diagnostics.md](references/diagnostics.md) | A compile, link, sanitizer, or clang-tidy error, or any urge to cast, suppress, or add `mutable` |
| [references/ownership.md](references/ownership.md) | Allocating, storing pointers, references, or views, lambdas and callbacks, threads, C create/destroy APIs |
| [references/conversions.md](references/conversions.md) | Casts, mixed signed/unsigned arithmetic, narrowing, enums, byte buffers, type punning |
| [references/traps.md](references/traps.md) | Reviewing code, or code involving moves, special member functions, containers, strings, headers, or concurrency |
| [references/c.md](references/c.md) | Writing or reviewing C (not C++) |

## Tooling

- `scripts/check.sh` is the definition of done. It builds with sanitizers, runs the tests, and runs clang-tidy on your changes. Run it with `--help` to see its options. Project settings live in `.agents/c-cpp-guardrails.env`.
- `scripts/stop-hook.sh` is a Claude Code `Stop` hook that runs the check before the agent finishes.
- `assets/cmake/AgentGuardrails.cmake` provides strict warnings, warnings as errors, and standard-library hardening for CMake targets.
- `assets/clang-tidy.yaml` is the recommended `.clang-tidy`.
- `assets/c-cpp-guardrails.env.example` is the settings template.

If a project doesn't use these yet, suggest adding them. Don't add them without asking.
