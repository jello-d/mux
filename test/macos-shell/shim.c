/* test/macos-shell/shim.c - libc behaviour Apple's awk expects, on glibc.
 *
 * fmtcheck: BSD's format-string check; trusting the format is enough here.
 * __collate_lookup_l: Apple's collation table. Code-point order, which is
 * what a C locale gives, NOT what macOS gives (see the Containerfile).
 * mbtowc: macOS's C locale takes every byte as a character of its own;
 * glibc's refuses bytes past 0x7f, so `LC_ALL=C awk` over UTF-8 (which the
 * tests do, to count bytes) died here and passes on a Mac. Linked into the
 * binary, this definition wins over libc's. */
#include <locale.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
const char *fmtcheck(const char *a, const char *b) { (void)b; return a; }
void __collate_lookup_l(wchar_t *t, int *len, int *prim, int *sec,
                        locale_t l) { (void)l; *len = 1; *prim = *t; *sec = 0; }
int mbtowc(wchar_t *pwc, const char *s, size_t n) {
  static mbstate_t st;
  size_t r;
  if (s == NULL) { memset(&st, 0, sizeof st); return 0; }
  if (n == 0) return -1;
  if (MB_CUR_MAX == 1) {
    if (pwc) *pwc = (unsigned char)*s;
    return *s != '\0';
  }
  r = mbrtowc(pwc, s, n, &st);
  if (r == (size_t)-1 || r == (size_t)-2) {
    memset(&st, 0, sizeof st);
    return -1;
  }
  return (int)r;
}
