# Writing C

C has no RAII, no references, no templates, and few type checks, so conventions do the work. Everything in `traps.md` under "Undefined behavior" applies to C too.

## Allocation

```c
struct item *items = malloc(n * sizeof *items);   /* n * size can overflow */
struct item *items = calloc(n, sizeof *items);    /* checks the overflow and zeroes the memory */
if (!items) return ERR_NOMEM;                     /* check every allocation */

p = realloc(p, new_size);                         /* leaks the old block if realloc fails */
void *tmp = realloc(p, new_size);                 /* do this instead */
if (!tmp) { /* p is still valid; handle the error */ }
p = tmp;
```

- Write `sizeof *p`, not `sizeof(struct item)`, so the size follows the pointer's type.
- Don't cast the result of `malloc` in C. `void *` converts implicitly, and the cast only hides mistakes.
- `realloc(p, 0)` is implementation-defined, and undefined in C23. Don't call it.
- `free(NULL)` is a no-op. After freeing a pointer that outlives the statement, set it to `NULL`.
- Check size arithmetic before allocating: `if (n > SIZE_MAX / elem_size) return ERR_OVERFLOW;`.

## Error handling with one exit

```c
int load(const char *path, struct config *out)
{
    int rc = -1;
    FILE *f = NULL;
    char *buf = NULL;

    f = fopen(path, "rb");
    if (!f) goto cleanup;
    buf = malloc(BUF_SIZE);
    if (!buf) goto cleanup;
    if (parse(f, buf, out) != 0) goto cleanup;
    rc = 0;

cleanup:
    free(buf);
    if (f) fclose(f);
    return rc;
}
```

Initialize every resource to `NULL` at the top, release them in reverse order at `cleanup`, and keep a single `return`.

## Ownership by convention

- `foo_create()` returns an owned pointer, and `foo_destroy(foo *)` accepts `NULL`.
- Document every pointer parameter: borrowed (and for how long) or transferred.
- A struct that stores a borrowed pointer must document what has to outlive it.
- Getters that return internal pointers must say how long the pointer stays valid.

## Strings

- Never use `gets`, `strcpy`, `strcat`, `sprintf`, or `scanf("%s")` without a width.
- `strncpy` doesn't add a terminator when the source is too long, and it pads with zeros. Don't use it as a "safe strcpy".
- Use `snprintf` and check the result: a negative value is an error, and a value `>= size` means the output was truncated.
- Use `strlcpy`/`strlcat` only if the platform has them (BSD, macOS, glibc 2.38+) or the project provides them.
- Use `strtol` and its relatives instead of `atoi`: set `errno = 0`, check `endptr`, and check for `ERANGE`.

## Format strings

- Never pass external data as the format: `printf(user_text)` is a vulnerability. Write `printf("%s", user_text)`.
- The format must match the argument types: `%zu` for `size_t`, `PRId64` from `<inttypes.h>` for `int64_t`, `%p` with a `void *` argument. A mismatch is UB. `-Wformat=2` catches most of these.

## Declarations

- Before C23, `void f()` means "unspecified arguments". Write `void f(void)` (`-Wstrict-prototypes`).
- Never fix "implicit declaration of function" by writing your own prototype. Include the header that declares it.
- Give functions that are only used in one file `static` linkage. Declare every non-static function in a header (`-Wmissing-prototypes`).
- Use `restrict` only when the pointers truly never alias. Lying to the compiler is UB.

## Macros

- Parenthesize every parameter and the whole expansion: `#define SQUARE(x) ((x) * (x))`.
- Wrap multi-statement macros in `do { ... } while (0)`.
- Never pass arguments with side effects (`MAX(i++, j)` evaluates `i++` twice).
- Prefer `static inline` functions and `enum` constants over macros.

## Integers

- Integer promotions apply to everything narrower than `int`, which makes arithmetic on `uint8_t` and `uint16_t` surprising (see `conversions.md`).
- Use `size_t` for sizes and indices. `ssize_t` is POSIX, not standard C.
- Check overflow with `ckd_add`, `ckd_sub`, and `ckd_mul` (C23 `<stdckdint.h>`) or `__builtin_*_overflow`.
- Variable-length arrays can overflow the stack with an attacker-controlled size. Avoid them (`-Wvla`).

## Varargs

- Every `va_start` needs a matching `va_end`.
- Arguments are promoted: `float` becomes `double`, and `char`/`short` become `int`. Pass the promoted type to `va_arg`.

## C called from C++

- Wrap shared headers in `#ifdef __cplusplus extern "C" { #endif`.
- Callbacks from C must not let C++ exceptions escape. Catch everything at the boundary.
