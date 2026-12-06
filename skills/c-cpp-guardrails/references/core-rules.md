# C/C++ core rules

These rules apply to every C or C++ change. Paths are relative to the `c-cpp-guardrails` skill folder.

## Diagnostics are information, not obstacles

A compiler, linker, sanitizer, or clang-tidy error means the code is wrong or the design doesn't fit. Fix the cause. Do none of these without asking the user first and explaining why:

- Add a cast (C-style, `static_cast`, `const_cast`, `reinterpret_cast`) to make a type error go away.
- Suppress a diagnostic: `NOLINT`, `#pragma ... diagnostic ignored`, `-w`, `-Wno-...`, `-fpermissive`, removing `-Werror`, or `(void)` on a `[[nodiscard]]` result.
- Add `mutable`, or remove `const`, to get past a const error.
- Switch to `shared_ptr`, a global, or an extra copy to get away from a lifetime error.
- Change a public header, signature, or ABI only to make one call site compile.
- Disable, skip, or loosen a test, a sanitizer, or a check.

When a build fails, fix the **first** error, rebuild, and repeat: later errors are often caused by the first one. Read `references/diagnostics.md` when an error's cause isn't obvious.

## Ownership and lifetimes

C++ has Rust's ownership vocabulary but no borrow checker. Make ownership visible in types and keep borrows short.

- No `new`/`delete`, and no `malloc`/`free` in C++. Owners are values, containers, and `std::unique_ptr`. Use `std::shared_ptr` only with a comment saying who shares the object and why.
- Raw pointers and references never own. A raw pointer means "borrowed, may be null".
- `std::span`, `std::string_view`, references, raw pointers, and iterators are for parameters and locals. Storing one in a member, container, global, or lambda capture needs a comment naming what keeps the target alive.
- Never hold a reference, pointer, iterator, or view into a container across an operation that can reallocate it or erase from it.
- Never return or store a view of a temporary.
- No `[&]` or `[this]` captures in lambdas that are stored, returned, or run on another thread.
- `const` by default. Rule of zero: let members manage resources. If you write any of the destructor, copy operations, or move operations, handle all five.
- In C: `x_create`/`x_destroy` pairs, every pointer parameter documented as borrowed or transferred, and one `goto cleanup` exit for error paths.

Read `references/ownership.md` before designing anything that stores pointers, views, or callbacks.

## Conversions

- No C-style casts in C++. Use `static_cast` for well-defined conversions.
- `reinterpret_cast` and `const_cast` need a comment explaining why they are valid, and a mention in your report.
- Narrowing must be checked (`std::in_range`, `gsl::narrow`, or the project's helper) unless the range is proven right there.
- To reinterpret bytes, use `std::bit_cast` or `std::memcpy`, never a pointer cast.
- Don't mix signed and unsigned in comparisons or arithmetic. Fix the types instead of casting at the comparison.
- Prefer strong types (`struct UserId { std::int64_t value; };`, `enum class`) over bare integers for IDs, units, and indices.

Details are in `references/conversions.md`.

## Use only what the project uses

- Match the project's language standard, compilers, and dependencies. Find them before writing code (`CMAKE_CXX_STANDARD` or `cxx_std_*` in CMake, `compile_commands.json`). Don't use a newer standard's features or add a library without asking.
- Match the project's error handling (exceptions, error codes, or `expected`). Never let an exception cross a C API, a thread boundary, or a destructor.

## Done means verified

"It compiles" and "the tests pass in a debug build" are not evidence: undefined behavior often works until optimization or another compiler changes it. Before saying a C/C++ change is done, run the check from the project root and read its summary:

    scripts/check.sh                      # address + undefined-behavior sanitizers
    scripts/check.sh --sanitize thread    # also run this if you touched threads or atomics

- Every step must say PASS. Report SKIP and WARN steps to the user exactly as printed: they mean something was not verified.
- clang-tidy findings on lines you didn't change are pre-existing. Don't fix unrelated code without asking; mention them.
- If you can't make a step pass, stop and explain why. Don't weaken the check.
- If new code has no test exercising it, say so.

`references/traps.md` lists the classic mistakes. Skim it before reviewing C/C++ code. If you're writing C rather than C++, also read `references/c.md`.
