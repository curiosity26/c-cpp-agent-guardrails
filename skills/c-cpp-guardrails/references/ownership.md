# Ownership and lifetimes

Think in Rust terms: every object has exactly one owner, and borrows must not outlive it. C++ gives you the types to say this but nothing checks it, so the discipline has to come from you and from the sanitizers.

## Rust to C++

| Rust | C++ | Notes |
|---|---|---|
| `T` (owned value) | `T` | Prefer values. Move them with `std::move`. |
| `Box<T>` | `std::unique_ptr<T>` | Create with `std::make_unique`. Use it for polymorphism and for objects whose address must stay fixed. |
| `Rc<T>` / `Arc<T>` | `std::shared_ptr<T>` | Rarely. The reference count is atomic, but the pointee is **not** thread-safe. |
| `Weak<T>` | `std::weak_ptr<T>` | Breaks cycles, and lets callbacks check that their target is still alive |
| `&T` | `const T&`, or `const T*` if it can be null | Borrowed and read-only |
| `&mut T` | `T&`, or `T*` if it can be null | Borrowed and mutable |
| `&[T]` / `&mut [T]` | `std::span<const T>` / `std::span<T>` | C++20. Before that, pass a pointer and a length, or the container by reference. |
| `&str` | `std::string_view` | **Not null-terminated.** Never pass `.data()` to a C API that expects a C string. |
| `Option<T>` | `std::optional<T>` | Check it before dereferencing. `*opt` on an empty optional is UB. |
| `Result<T, E>` | `std::expected<T, E>` (C++23), or the project's equivalent | Match the project's error-handling style |

## Choosing parameter and return types

| Intent | Parameter type |
|---|---|
| Read a cheap type (ints, small trivially copyable structs) | `T` |
| Read anything else | `const T&` |
| Read something that may be absent | `const T*` |
| Modify the caller's object | `T&` |
| Take ownership (a sink) | `T` by value, or `std::unique_ptr<T>` by value, and the caller passes `std::move(x)` |
| Read a contiguous sequence | `std::span<const T>` |
| Read a string without storing it | `std::string_view` |
| Store a string | `std::string` by value, then move it into place |

Return owned results by value. Copy elision makes this cheap, so never write `return std::move(local);`. Return a reference or view only to something that clearly outlives the call, such as a member of `*this`. Never return one to a local or to a parameter that might be bound to a temporary. On Clang, mark functions that return a view of a parameter with `[[clang::lifetimebound]]`.

## Dangling patterns to avoid

```cpp
// 1. A view of a temporary: the temporary dies at the end of the statement.
std::string_view name = first + " " + last;   // dangles immediately
std::span<const int> s = make_vector();       // dangles immediately

// 2. A getter returning a reference, called on a temporary.
const std::string& n = get_user().name();     // the User is gone
// (Binding directly to a data member, as in get_user().name_, does extend the lifetime.
//  A member function returning a reference does not.)

// 3. A range-for over a member of a temporary (fixed only in C++23).
for (auto& x : make_obj().items()) { }        // make_obj()'s result is already destroyed

// 4. Holding a reference or iterator while the container changes.
auto& first = v[0];
v.push_back(x);                               // may reallocate: `first` dangles

// 5. A stored or asynchronous lambda capturing by reference.
std::thread t([&] { use(local); }); t.detach();   // `local` dies first
button.on_click([this] { refresh(); });           // `this` may be destroyed first

// 6. Keeping c_str() or data() after the string changes or dies.
const char* p = s.c_str(); s += "x";          // p may dangle

// 7. std::min or std::max with a temporary argument.
const auto& m = std::max(a, b + 1);           // returns a reference to a temporary
```

What invalidates what:

- **`vector`, `string`, `deque`**: growth (`push_back`, `insert`, `resize`, `reserve`) may invalidate every reference and iterator. `erase` invalidates from the erase point onward.
- **`unordered_map` / `unordered_set`**: a rehash invalidates iterators but not references to elements. `erase` invalidates the erased element only.
- **`map`, `set`, `list`**: inserting invalidates nothing. `erase` invalidates only the erased element.

## Storing borrows

Storing a pointer, reference, view, span, or iterator in a member, container, global, or capture creates a lifetime contract the compiler won't enforce. When you have to do it:

1. Write a comment saying what keeps the target alive and why it outlives the holder.
2. Prefer structures that make the contract hold: the owner holds the borrower (a parent owns its children, and children point back to the parent), or the borrower is destroyed in the owner's destructor.
3. For callbacks that can outlive their target, capture a `std::weak_ptr` and check it, or hand out a subscription handle whose destructor unsubscribes.

## `shared_ptr` is a design decision, not a fix

`shared_ptr` is right when ownership really is shared and the last user can't be known in advance, for example an async operation that may outlive the object that started it. It is wrong as a way to stop a crash you don't understand. Costs: unclear destruction timing, cycles that leak (break them with `weak_ptr`), and atomic reference counting. Pass `T&` to functions that only use the object. Pass `shared_ptr` by value only when the function keeps a copy. `enable_shared_from_this` only works on objects already owned by a `shared_ptr`.

## Wrapping C resources

```cpp
struct FileCloser {
    void operator()(std::FILE* f) const noexcept { if (f) std::fclose(f); }
};
using FilePtr = std::unique_ptr<std::FILE, FileCloser>;

FilePtr f{std::fopen(path, "rb")};
if (!f) { /* handle error */ }
```

Every C handle (a `FILE*`, socket, library context, or lock) should be owned by an RAII type from the moment it's acquired.

## Moves

- A moved-from object is valid but its value is unspecified. Only assign to it or destroy it. clang-tidy's `bugprone-use-after-move` catches many cases.
- `std::move` on a `const` object silently copies.
- Mark move constructors and move assignment `noexcept`, or `std::vector` will copy instead of move when it grows.

## Threads

- Data used by more than one thread needs one owner and a stated synchronization strategy (a mutex guarding named fields, or atomics).
- Prefer `std::jthread` (C++20), which joins on destruction. Never detach a thread that borrows anything.
- The objects a thread uses must outlive the thread. Pass ownership in (by value or `unique_ptr`), or join before the owner dies.

## C conventions

- Name pairs consistently: `foo_create`/`foo_destroy` when the library allocates, and `foo_init`/`foo_deinit` when the caller provides the memory.
- Document every pointer parameter: `/* borrows name; it must outlive the returned object */` or `/* takes ownership of buf; the caller must not free it */`.
- Use one `goto cleanup` exit per function that acquires resources (see `c.md`).
- After `free(p)`, set `p = NULL` if `p` outlives the statement, so a double free becomes a harmless `free(NULL)`.
- Use `__attribute__((cleanup))` only if the project already relies on GNU extensions.
