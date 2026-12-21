/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

/* Locales: every environment the system makes has LANG=C.UTF-8, and
   /usr/lib/locale/C.utf8 holds the locale (glibc's compiled files,
   which mlibc reads), so setlocale(LC_ALL, "") gives UTF-8: multibyte
   characters decode and encode, the wide character classes and case
   come from the locale's tables, and CJK characters are two columns
   wide. Any other UTF-8 locale name gets the same data. The "C" locale stays single-byte. The group leaves the "C" locale
   set, as it found it. */

#define _GNU_SOURCE
#include <ctype.h>
#include <langinfo.h>
#include <limits.h>
#include <locale.h>
#include <sys/types.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <wchar.h>
#include <wctype.h>

#include "ctest.h"

/* "é日本": e acute (2 bytes), then two CJK ideographs (3 bytes each). */
static const char sample[] = "\xc3\xa9\xe6\x97\xa5\xe6\x9c\xac";

static int names_utf8(const char *name) {
	return name && (strcasestr(name, "utf8") || strcasestr(name, "utf-8"));
}

static void check_ascii_c_locale(void) {
	mbstate_t state;
	memset(&state, 0, sizeof(state));
	wchar_t wide = 0;
	size_t length = mbrtowc(&wide, sample, sizeof(sample) - 1, &state);
	/* One byte at a time (mlibc passes bytes above 127 on alone), never
	   a two-byte character. */
	CHECK(length != 2 && wide != 0xE9, "mbrtowc of e acute in the C locale: %zd", (ssize_t)length);
	CHECK(strcmp(nl_langinfo(CODESET), "UTF-8") != 0, "C locale codeset %s", nl_langinfo(CODESET));
}

static void check_decoding(void) {
	mbstate_t state;
	memset(&state, 0, sizeof(state));
	wchar_t wide = 0;
	size_t length = mbrtowc(&wide, sample, sizeof(sample) - 1, &state);
	CHECK(length == 2 && wide == 0xE9, "mbrtowc of e acute: %zd, U+%04X", (ssize_t)length, (unsigned)wide);
	length = mbrtowc(&wide, sample + 2, sizeof(sample) - 3, &state);
	CHECK(length == 3 && wide == 0x65E5, "mbrtowc of a CJK ideograph: %zd, U+%04X", (ssize_t)length,
		(unsigned)wide);
	/* A sequence fed a byte at a time. */
	memset(&state, 0, sizeof(state));
	CHECK(mbrtowc(&wide, sample + 5, 1, &state) == (size_t)-2, "first byte of three is incomplete");
	CHECK(mbrtowc(&wide, sample + 6, 1, &state) == (size_t)-2, "second byte of three is incomplete");
	CHECK(mbrtowc(&wide, sample + 7, 1, &state) == 1 && wide == 0x672C, "third byte completes U+672C: U+%04X",
		(unsigned)wide);
	CHECK(mblen(sample, sizeof(sample) - 1) == 2, "mblen of e acute");

	wchar_t text[8];
	size_t count = mbstowcs(text, sample, 8);
	CHECK(count == 3 && text[0] == 0xE9 && text[1] == 0x65E5 && text[2] == 0x672C, "mbstowcs: %zd",
		(ssize_t)count);
	CHECK(wcswidth(text, count) == 5, "wcswidth of e acute and two ideographs: %d", wcswidth(text, count));

	char bytes[MB_LEN_MAX];
	memset(&state, 0, sizeof(state));
	length = wcrtomb(bytes, 0x65E5, &state);
	CHECK(length == 3 && memcmp(bytes, "\xe6\x97\xa5", 3) == 0, "wcrtomb of U+65E5: %zd", (ssize_t)length);
	char back[16];
	CHECK(wcstombs(back, text, sizeof(back)) == 8 && strcmp(back, sample) == 0, "wcstombs gives the text back");
	/* Bytes that are no UTF-8. */
	memset(&state, 0, sizeof(state));
	CHECK(mbrtowc(&wide, "\xff", 1, &state) == (size_t)-1, "0xFF is an invalid sequence");
}

static void check_classes(void) {
	CHECK(wcwidth(0x65E5) == 2, "wcwidth of a CJK ideograph: %d", wcwidth(0x65E5));
	CHECK(wcwidth(0xE9) == 1, "wcwidth of e acute: %d", wcwidth(0xE9));
	CHECK(wcwidth(L'a') == 1, "wcwidth of a: %d", wcwidth(L'a'));
	CHECK(wcwidth(0x0301) == 0, "wcwidth of a combining accent: %d", wcwidth(0x0301));
	CHECK(iswalpha(0xE9) && iswalpha(0x65E5) && !iswalpha(L'1'), "iswalpha");
	CHECK(iswupper(0xC9) && iswlower(0xE9), "iswupper and iswlower");
	CHECK(towupper(0xE9) == 0xC9 && towlower(0xC9) == 0xE9, "towupper of e acute: U+%04X",
		(unsigned)towupper(0xE9));
	CHECK(iswspace(0x3000) && iswprint(0x65E5) && !iswprint(0x7F), "iswspace and iswprint");
	/* Single bytes stay ASCII: a byte above 127 is no letter on its own. */
	CHECK(isalpha('a') && !isalpha(0xE9), "isalpha of bytes");
}

void test_locale(void) {
	const char *language = getenv("LANG");
	CHECK(language && strcmp(language, "C.UTF-8") == 0, "LANG is %s", language ? language : "(unset)");

	CHECK(strcmp(setlocale(LC_ALL, NULL), "C") == 0, "a program starts in the C locale: %s",
		setlocale(LC_ALL, NULL));
	check_ascii_c_locale();

	if (!language)
		setenv("LANG", "C.UTF-8", 1);
	const char *name = setlocale(LC_ALL, "");
	CHECK(names_utf8(name), "setlocale(LC_ALL, \"\") gives %s", name ? name : "(null)");
	if (!name)
		return;
	CHECK(names_utf8(setlocale(LC_CTYPE, NULL)), "LC_CTYPE is %s", setlocale(LC_CTYPE, NULL));
	CHECK(strcmp(nl_langinfo(CODESET), "UTF-8") == 0, "codeset %s", nl_langinfo(CODESET));
	CHECK(MB_CUR_MAX >= 4, "MB_CUR_MAX %zd", (ssize_t)MB_CUR_MAX);
	CHECK(strcoll("a", "b") < 0 && strcoll("b", "a") > 0 && strcoll("a", "a") == 0, "strcoll");
	CHECK(strcmp(localeconv()->decimal_point, ".") == 0, "decimal point %s", localeconv()->decimal_point);
	check_decoding();
	check_classes();

	/* Other spellings of the name, and a locale object. */
	CHECK(names_utf8(setlocale(LC_ALL, "C.utf8")), "setlocale C.utf8");
	locale_t object = newlocale(LC_ALL_MASK, "C.UTF-8", (locale_t)0);
	CHECK(object != (locale_t)0, "newlocale C.UTF-8");
	if (object)
		freelocale(object);
	/* The system's one locale stands in for any UTF-8 one (a client's
	   LANG over ssh), under the name asked for; other codesets are
	   refused. */
	const char *other = setlocale(LC_ALL, "en_US.UTF-8");
	CHECK(other && strcmp(other, "en_US.UTF-8") == 0, "setlocale en_US.UTF-8 gives %s", other ? other : "(null)");
	CHECK(strcmp(nl_langinfo(CODESET), "UTF-8") == 0, "en_US.UTF-8 codeset %s", nl_langinfo(CODESET));
	CHECK(setlocale(LC_ALL, "xx_XX.ISO-8859-1") == NULL, "a locale the system lacks is refused");

	CHECK(strcmp(setlocale(LC_ALL, "C"), "C") == 0, "back to the C locale");
	check_ascii_c_locale();
}
