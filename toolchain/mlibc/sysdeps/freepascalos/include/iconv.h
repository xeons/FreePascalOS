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

/*
 * Character set conversion (generic/iconv.cpp): between UTF-8, ASCII,
 * ISO-8859-1, Windows-1252, UTF-16 and UTF-32 (with and without a byte
 * order), UCS-2 and UCS-4 and WCHAR_T; //TRANSLIT puts '?' for what the
 * target cannot hold and //IGNORE drops it.
 */

#ifndef _ICONV_H
#define _ICONV_H

#include <bits/size_t.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void *iconv_t;

iconv_t iconv_open(const char *__to, const char *__from);
size_t iconv(iconv_t __converter, char **__restrict __in, size_t *__restrict __in_left,
	char **__restrict __out, size_t *__restrict __out_left);
int iconv_close(iconv_t __converter);

#ifdef __cplusplus
}
#endif

#endif /* _ICONV_H */
