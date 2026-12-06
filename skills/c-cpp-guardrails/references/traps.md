# Known traps

These are the mistakes experienced C++ engineers learned about the hard way. Most of them compile cleanly and pass simple tests. Use this list as a review checklist.

## Undefined behavior

The compiler assumes UB never happens and optimizes on that basis. UB code can work in debug builds and break at `-O2`, on another compiler, or after an unrelated edit.

- **Signed integer overflow.** Overflow checks written after the fact (`if (a + b < a)`) can be deleted by the optimizer. Check before the operation, or use the overflow builtins (see `conversions.md`).
- **Out-of-bounds access**, including dereferencing a one-past-the-end pointer or iterator. `v[i]` is unchecked. Use `.at()` outside hot paths, and rely on the hardened standard library and ASan in tests.
- **Reading uninitialized memory.** `int x; if (cond) x = 1; use(x);`. Initialize at the declaration: `int x = 0;` or `T x{};`.
- **Null dereference.** After `*p`, the compiler may delete a later `if (p)` check.
- **Shifts** by a negative amount or by at least the bit width.
- **Strict aliasing**: accessing an object through a pointer to an unrelated type.
- **Data races.** Any unsynchronized concurrent access where one side writes.
- **Modifying a const object** through `const_cast`.
- **Use after free, after scope ends, or after a temporary dies** (see `ownership.md`).
- **Flowing off the end of a non-void function** without returning. Keep `-Wreturn-type` as an error.
- **A `std::optional`, iterator, or smart pointer dereferenced when empty or null.**

## Moves and copies

- Using an object after `std::move(x)`: its value is unspecified.
- `std::move` on a `const` object silently copies.
- `return std::move(local);` prevents copy elision (`-Wpessimizing-move`).
- A move constructor that isn't `noexcept` makes `std::vector` copy instead of move when it grows.
- Copying an object that holds an owning raw pointer gives a double free. Use the rule of zero, or delete the copy operations.

## Classes and inheritance

- A polymorphic base class needs a `public virtual` destructor (or a `protected` non-virtual one). Otherwise deleting through a base pointer is UB.
- **Slicing**: passing or storing a derived object as a base by value drops the derived part. Pass polymorphic types by reference or pointer.
- Virtual calls inside constructors and destructors don't dispatch to the derived class.
- Members are initialized in declaration order, not in the order of the initializer list (`-Wreorder`).
- Single-argument constructors should be `explicit` unless implicit conversion is intended.
- `operator=` must handle self-assignment. Copy-and-swap does this automatically.
- `Widget w();` declares a function (the "most vexing parse"). Write `Widget w;` or `Widget w{};`.

## Containers, algorithms, and strings

- Iterator invalidation: see the table in `ownership.md`.
- Erasing inside a loop: use `it = c.erase(it);` and don't increment afterward, or use `std::erase_if` (C++20).
- `std::remove` and `std::remove_if` don't shrink the container. Call `erase` afterward, or use `std::erase_if`.
- `map[key]` inserts a default value when the key is missing. Use `find`, `contains` (C++20), or `at` to read.
- `std::vector<int> v{5, 1}` holds two elements. `std::vector<int> v(5, 1)` holds five ones.
- `auto x = {1};` is a `std::initializer_list<int>`.
- `std::accumulate(v.begin(), v.end(), 0)` sums doubles into an `int`. Use `0.0` as the initial value.
- `std::vector<bool>` holds proxy objects, not `bool`s. `auto b = vb[0];` is a proxy that can dangle.
- `std::string_view` is not null-terminated, and a `std::string` built from a null `const char*` is UB.
- `sizeof` on an array function parameter gives the size of a pointer.
- Use `std::abs` from `<cmath>`/`<cstdlib>`. Calling C's `abs(int)` on a `long` or `double` truncates.

## Headers, linking, and initialization order

- Functions and variables defined in headers must be `inline` or templates. `static` in a header gives every translation unit its own copy.
- Never write `using namespace` in a header.
- Include what you use. Relying on transitive includes breaks with another compiler or standard library.
- One Definition Rule violations are silent. Examples: two different definitions of the same class, or translation units compiled with different ABI-affecting macros (`_GLIBCXX_DEBUG`). Keep flags consistent across a binary.
- Static initialization order across translation units is unspecified. A global that depends on another file's global may see it uninitialized. Use a function-local static instead.
- `extern "C"` guards belong in headers shared between C and C++.

## Concurrency

- `volatile` is not synchronization. Use `std::atomic` for flags and counters, and a mutex for invariants that span several fields.
- Check-then-act on shared state (`if (!m.contains(k)) m[k] = v;`) is a race even when each individual call is safe.
- Always use the predicate overload of `condition_variable::wait`, because of spurious wakeups.
- Taking two locks in different orders in different places causes deadlock. Use `std::scoped_lock(m1, m2)`.
- A detached thread that touches anything it doesn't own will eventually touch freed memory.
- Function-local static initialization is thread-safe. Lazily initializing a global by hand is not.
- Signal handlers may only call async-signal-safe functions and write `volatile std::sig_atomic_t` or lock-free atomics.

## Exceptions and errors

- A destructor that throws calls `std::terminate` (destructors are `noexcept` by default).
- Exceptions must not cross C code (callbacks from C libraries) or thread boundaries. Catch them at the boundary.
- Catch by `const&` (`catch (const std::exception& e)`). Catching by value slices.
- Ignored return codes: mark functions `[[nodiscard]]` and check every C API result.
- Read `errno` immediately after the failing call. Any other library call may overwrite it.
