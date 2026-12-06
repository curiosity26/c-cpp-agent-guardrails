# Casts and conversions

A cast tells the compiler "trust me". Every cast should be one you could defend in review. A cast added only because the compiler complained usually can't be.

## Which conversion to use

| You want to | Use |
|---|---|
| Widen safely (`int` to `long`, `float` to `double`) | Nothing: the implicit conversion is fine |
| A well-defined arithmetic or enum conversion | `static_cast<T>(x)` |
| Narrow (`int64_t` to `int32_t`, `size_t` to `int`) | A checked conversion (below), unless the range is proven right there and a comment says so |
| Convert an enum to its underlying value | `std::to_underlying(e)` (C++23) or `static_cast<std::underlying_type_t<E>>(e)` |
| Go from base to derived | `dynamic_cast` if you're not sure of the type. Use `static_cast` only when the dynamic type is guaranteed, with a comment saying why. |
| Remove `const` | Don't. Redesign. The only exception is calling a const-incorrect C API that is documented not to write, with a comment. |
| Read an object's bytes as another type | `std::bit_cast<T>(x)` (C++20) or `std::memcpy` into a `T` |
| Convert a pointer to an integer or back | `reinterpret_cast` with `std::uintptr_t`, plus a comment |
| Call through a function pointer of a different type | Never. It is undefined behavior. Write a wrapper with the right signature. |

C-style casts `(T)x` are banned in C++ because they silently fall back to `const_cast` or `reinterpret_cast` when `static_cast` wouldn't compile.

## Checked narrowing

C++20 integers:

```cpp
#include <concepts>
#include <stdexcept>
#include <utility>

template <std::integral To, std::integral From>
constexpr To checked_narrow(From v) {
    if (!std::in_range<To>(v)) throw std::out_of_range("checked_narrow: value out of range");
    return static_cast<To>(v);
}
```

Before C++20, use `gsl::narrow` from the Guidelines Support Library. Without exceptions, assert and abort, or return `std::optional`. Use the project's existing helper if it has one.

**Float to integer is UB when the value is out of range or NaN** (`static_cast<int>(1e10)`). Check the range before converting.

## Signed and unsigned

```cpp
for (size_t i = v.size() - 1; i >= 0; --i)   // never ends: i >= 0 is always true
if (idx < v.size() - 1)                      // v.size() - 1 is huge when v is empty
int n = -1; if (n < v.size())                // -1 converts to SIZE_MAX, so this is false
```

Instead:

- For reverse loops, use reverse iterators, `std::views::reverse`, or `for (size_t i = v.size(); i-- > 0;)`.
- For mixed comparisons, use `std::cmp_less`, `std::cmp_greater`, and so on (C++20), or make both sides the same type.
- `std::ssize(c)` (C++20) gives a signed size when you need to do arithmetic with it.
- Don't make something unsigned just because it "can't be negative". Unsigned arithmetic wraps silently, which turns bugs into huge values.

## Integer promotion surprises

```cpp
uint8_t a = 200, b = 100;
auto c = a + b;          // int 300, not uint8_t 44

uint16_t x = 0xFFFF;
auto y = x * x;          // both promote to int, and 0xFFFF * 0xFFFF overflows int: UB

1 << 31                  // UB in C and before C++20; well-defined (INT_MIN) since C++20
1u << 31                 // fine
x << n                   // UB if n is negative or >= the width of x's promoted type
```

To detect overflow, compute in a wider type, or use `__builtin_add_overflow` and its relatives (GCC/Clang), or `ckd_add` (C23 `<stdckdint.h>`). Don't check after the fact with `if (a + b < a)` on signed values: the compiler can delete that check because signed overflow "can't happen".

## Characters and bytes

- `isalpha(c)`, `toupper(c)` and the other `<ctype.h>` functions are UB for negative values other than `EOF`, and `char` is signed on most platforms. Write `isalpha(static_cast<unsigned char>(c))`. This is one of the few casts that's required for correctness.
- For raw bytes, use `std::byte` or `unsigned char`, not `char`.
- To read integers from a byte buffer, `memcpy` into the integer and then handle endianness (`std::endian` in C++20, `std::byteswap` in C++23). Never write `*reinterpret_cast<uint32_t*>(buf + off)`: it breaks aliasing and alignment rules.
- Union type punning is allowed in C but undefined in C++. Use `std::bit_cast`.

## Strong types instead of conversions

The best conversion is the one the type system makes unnecessary:

```cpp
struct UserId  { std::int64_t value; };
struct OrderId { std::int64_t value; };
void cancel(OrderId id);
cancel(UserId{42});           // compile error, which is what you want

enum class Unit { Meters, Feet };   // no implicit conversion to int
```

Use `enum class`, and write `switch` statements over enums without a `default:` case. Then `-Wswitch` flags every switch that misses a newly added enumerator.
