# Responding to diagnostics

A diagnostic is the toolchain telling you something you didn't know. In C and C++, the edit that silences it is often the edit that hides a bug. This file says what common errors usually mean and what to do instead.

## Tempting fixes and what they hide

| Tempting fix | What it usually hides | Do this instead |
|---|---|---|
| `const_cast` so you can pass a const object to a non-const function | The function should take `const T&`, or you need a copy, or the object shouldn't be const. Writing to a truly const object through `const_cast` is undefined behavior. | Fix the callee's signature, or copy. Ask before changing a public signature. |
| A C-style cast or `static_cast` for "invalid conversion" or "incompatible pointer types" | A wrong declared type, a function pointer with the wrong signature (calling through it is UB), an incomplete type from a missing include, or base/derived confusion | Fix the declaration or include. For downcasts use `dynamic_cast`, or `static_cast` only where the dynamic type is guaranteed and a comment says so. |
| `reinterpret_cast` between unrelated types | A strict-aliasing violation, which the optimizer may silently miscompile | `std::bit_cast`, or `std::memcpy` into a real object |
| A cast to quiet `-Wsign-compare`, `-Wconversion`, or `-Wsign-conversion` | Real overflow or underflow, such as `i < v.size() - 1` when `v` is empty | Make the types agree. Use `std::cmp_less` or `std::in_range` (C++20), or a checked narrow. See `conversions.md`. |
| `(void)` or `[[maybe_unused]]` on a `[[nodiscard]]` result | An ignored error | Handle the result or return it to the caller |
| `mutable` to get past a const error | Broken logical constness | `mutable` is only for caches and mutexes that don't change observable state, and it must be thread-safe |
| Switching to `shared_ptr` to fix a use-after-free | Nobody decided who owns the object | Pick one owner (see `ownership.md`). Shared ownership hides the bug, and cycles leak. |
| Adding `static` to a function or variable in a header to fix "multiple definition" | Each translation unit gets its own copy, so a variable has separate state per file | Functions defined in headers get `inline`. Variables get `inline` (C++17), or an `extern` declaration in the header plus one definition in a `.cpp`. |
| Adding `extern "C"` to fix an undefined reference | It's only correct if the definition is compiled as C | Check how the definition is compiled. Put `extern "C"` in the C header's `#ifdef __cplusplus` guard. |
| Removing `override` when the compiler says it "does not override" | A signature mismatch (const, reference, or parameter type), so the base virtual function is never overridden | Fix the signature to match the base |
| Removing `explicit` so an implicit conversion compiles | Silent conversions everywhere else | Convert explicitly at the call site |
| Adding `std::move` to fix "call to deleted copy constructor" | Often correct, but the source is now moved-from | Make sure nothing uses the source afterward |
| Declaring a function yourself to fix "implicit declaration" or "not declared" | A missing include, and a guessed prototype can be wrong (UB) | Include the header that declares it |
| `-fpermissive`, `-w`, `#pragma ... diagnostic ignored`, `NOLINT` | Anything | Ask the user first. If a suppression is truly right, scope it to one line and name the check and the reason: `// NOLINT(check-name): reason` |
| Changing the test input so a sanitizer stops firing | The bug | Fix the code. The test found something real. |

## Reading compiler errors

- **Fix the first error, rebuild, and repeat.** One missing include or typo can produce hundreds of follow-on errors.
- **Template errors**: the first `error:` line says what failed. The `in instantiation of` and `required from` lines lead back to where your code triggered it. Find the first frame in a file you own, which is usually the real mistake. For concepts and `static_assert`, the "because" lines name the requirement that wasn't met.
- **"No matching function"**: read the candidate list. Each candidate says why it was rejected (argument N, a const mismatch, a deduction failure).
- **An error in a standard library header** is almost never a library bug. Look for the frame in your own code.

## Linker errors

| Error | Usual causes |
|---|---|
| `undefined reference to X` or `Undefined symbols: X` | The source file defining X isn't in the target. The library isn't in `target_link_libraries`. A template is defined in a `.cpp` instead of a header. The declaration and definition differ (namespace, const, parameter types). C++ code calls a C function without `extern "C"`. A static data member is declared but never defined (before C++17 `inline` variables). |
| `undefined reference to vtable for X` | The class's first non-inline virtual function (its key function) is declared but never defined, or its `.cpp` isn't built |
| `multiple definition of X` or `duplicate symbol X` | A non-inline function or variable is defined in a header, or the same source is compiled into two targets that get linked together |
| Unresolved `__asan_*`, `__ubsan_*`, or `__tsan_*` symbols | Some objects were compiled with `-fsanitize` but the final link didn't use it. Sanitizer flags must be on both compile and link, for every target. |

## Sanitizer reports

- **AddressSanitizer** prints up to three stacks: where the bad access happened, where the memory was freed, and where it was allocated. The bug is usually at the free (the lifetime ended too early) or the access (a stale pointer was kept).
  - `heap-use-after-free`: a pointer, reference, view, or iterator outlived its object.
  - `stack-use-after-return` or `stack-use-after-scope`: a reference or view to a local escaped.
  - `heap-buffer-overflow` or `stack-buffer-overflow`: wrong index or size arithmetic, often off by one or an unsigned underflow.
  - `container-overflow`: an access past `size()` but within `capacity()`.
  - `detected memory leaks`: an owner was never released. Find the allocation stack and decide who owns it.
- **UndefinedBehaviorSanitizer** names the UB directly: `signed integer overflow`, `shift exponent`, `load of misaligned address` (usually a pointer cast), `member call on null pointer`, `downcast of address ... which does not point to an object of type` (a bad `static_cast`), or `float-cast-overflow`.
- **ThreadSanitizer** `data race`: two stacks, at least one of them a write, with no common lock. Add real synchronization (a mutex or atomics with the right ordering). `volatile` and `sleep` are not fixes. A `lock-order-inversion` is a potential deadlock, so take locks in one consistent order or use `std::scoped_lock`.

- **A trap with no message** (`Trace/BPT trap`, `Illegal instruction`, SIGTRAP, SIGILL, or ASan's `TRAP on unknown address`) is usually a hardened standard-library assertion: an out-of-bounds `operator[]`, `front()` or `back()` on an empty container, or a bad iterator. The first stack frames name the container operation. The frame below them is your bug.

The check builds with `-fno-sanitize-recover=all`, so the first UBSan finding fails the test instead of only printing a warning.

## clang-tidy findings

Each finding names its check in brackets. Findings reported as errors (from `WarningsAsErrors`) are the ones most likely to be real bugs. If you believe a finding is a false positive, explain why to the user and ask before suppressing it. A finding on a line you didn't change is pre-existing: mention it, but don't fix unrelated code without asking.
