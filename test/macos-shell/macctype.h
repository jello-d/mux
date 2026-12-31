/* test/macos-shell/macctype.h - macOS's ctype for single bytes, on glibc.
 *
 * Forced into every bash 3.2 source file (-include). In a multibyte locale,
 * macOS answers isalnum/isalpha for a byte past 0x7f as the Unicode code
 * point of that value; glibc answers no. bash names a variable with
 * isalnum, so on a Mac `"$x…"` reads the name `x\342` (0xE2 is a letter)
 * and dies unbound under set -u, while glibc stops at the ASCII end. */
#include <ctype.h>
#include <stddef.h>
#include <wctype.h>
/* What MB_CUR_MAX expands to, declared bare: an early <stdio.h> or
 * <stdlib.h> clashes with bash's own statics (mkbuiltins' rename). */
extern size_t __ctype_get_mb_cur_max(void);
static inline int mac_hi(int c, int alnum) {
  int b = c & 0xff;
  if (c == -1) return 0;
  if (b < 128) return alnum ? isalnum(b) : isalpha(b);
  if (__ctype_get_mb_cur_max() == 1) return 0;
  return alnum ? iswalnum((wint_t)b) : iswalpha((wint_t)b);
}
#undef isalnum
#undef isalpha
#define isalnum(c) mac_hi((c), 1)
#define isalpha(c) mac_hi((c), 0)
