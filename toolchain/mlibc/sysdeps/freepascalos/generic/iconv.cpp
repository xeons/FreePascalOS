// FreePascalOS
// Copyright (C) 2026 Brandon Scott
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// iconv: each conversion decodes one character of the source set to a
// code point and encodes it in the target set. A character that is not
// complete at the end of the input stops with EINVAL, a malformed one
// with EILSEQ, a full output buffer with E2BIG, as POSIX says; a
// character the target cannot hold is EILSEQ unless the target asked
// //TRANSLIT ('?' instead, counted as irreversible) or //IGNORE.

#include <errno.h>
#include <iconv.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

namespace {

enum class Encoding {
	Utf8,
	Ascii,
	Latin1,
	Windows1252,
	Utf16,     // a byte order mark if any, else big endian
	Utf16Big,
	Utf16Little,
	Ucs2Big,
	Ucs2Little,
	Utf32,     // a byte order mark if any, else big endian
	Utf32Big,
	Utf32Little,
};

struct Converter {
	Encoding from;
	Encoding to;
	bool translit;
	bool ignore;
	// UTF-16 and UTF-32 sources: the byte order the mark chose.
	bool source_little;
	bool source_order_known;
	// UTF-16 and UTF-32 targets write a mark first.
	bool target_mark_written;
};

// Windows-1252's 0x80-0x9F (0 where it has no character).
const uint16_t windows_1252_high[32] = {
	0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
	0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
	0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
	0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
};

// Compares a name without case, '-' and '_' ("utf8" is "UTF-8").
bool same_name(const char *given, const char *known) {
	for (;;) {
		while (*given == '-' || *given == '_')
			given++;
		while (*known == '-' || *known == '_')
			known++;
		if (!*given || !*known)
			return !*given && !*known;
		char a = *given, b = *known;
		if (a >= 'a' && a <= 'z')
			a -= 32;
		if (b >= 'a' && b <= 'z')
			b -= 32;
		if (a != b)
			return false;
		given++;
		known++;
	}
}

bool encoding_named(const char *name, Encoding *encoding) {
	struct Known {
		const char *name;
		Encoding encoding;
	};
	static const Known names[] = {
		{"UTF-8", Encoding::Utf8}, {"UTF8", Encoding::Utf8},
		{"ASCII", Encoding::Ascii}, {"US-ASCII", Encoding::Ascii}, {"ANSI_X3.4-1968", Encoding::Ascii},
		{"646", Encoding::Ascii}, {"C", Encoding::Ascii}, {"POSIX", Encoding::Ascii},
		{"ISO-8859-1", Encoding::Latin1}, {"ISO8859-1", Encoding::Latin1}, {"LATIN1", Encoding::Latin1},
		{"L1", Encoding::Latin1}, {"ISO_8859-1", Encoding::Latin1},
		{"WINDOWS-1252", Encoding::Windows1252}, {"CP1252", Encoding::Windows1252},
		{"UTF-16", Encoding::Utf16}, {"UTF-16BE", Encoding::Utf16Big}, {"UTF-16LE", Encoding::Utf16Little},
		{"UCS-2", Encoding::Ucs2Big}, {"UCS-2BE", Encoding::Ucs2Big}, {"UCS-2LE", Encoding::Ucs2Little},
		{"UTF-32", Encoding::Utf32}, {"UTF-32BE", Encoding::Utf32Big}, {"UTF-32LE", Encoding::Utf32Little},
		{"UCS-4", Encoding::Utf32Big}, {"UCS-4BE", Encoding::Utf32Big}, {"UCS-4LE", Encoding::Utf32Little},
		// wchar_t is 32 bits, in the machine's (little endian) order.
		{"WCHAR_T", Encoding::Utf32Little},
	};
	for (const Known &known : names) {
		if (same_name(name, known.name)) {
			*encoding = known.encoding;
			return true;
		}
	}
	return false;
}

// Splits "NAME//TRANSLIT//IGNORE" into the name and its suffixes.
bool parse_name(const char *text, Encoding *encoding, bool *translit, bool *ignore) {
	char name[64];
	const char *suffix = strstr(text, "//");
	size_t length = suffix ? (size_t)(suffix - text) : strlen(text);
	if (length >= sizeof(name))
		return false;
	memcpy(name, text, length);
	name[length] = 0;
	// The empty name is the locale's character set: UTF-8.
	if (!length)
		strcpy(name, "UTF-8");
	while (suffix) {
		suffix += 2;
		if (strncasecmp(suffix, "TRANSLIT", 8) == 0)
			*translit = true;
		else if (strncasecmp(suffix, "IGNORE", 6) == 0)
			*ignore = true;
		suffix = strstr(suffix, "//");
	}
	return encoding_named(name, encoding);
}

uint32_t read16(const unsigned char *p, bool little) {
	return little ? (uint32_t)(p[0] | (p[1] << 8)) : (uint32_t)((p[0] << 8) | p[1]);
}

uint32_t read32(const unsigned char *p, bool little) {
	return little ? ((uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24))
		: (((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3]);
}

// Decodes one character: its code point and how many bytes it took
// (0: the input ends inside it; -1: malformed). Byte order marks of
// UTF-16 and UTF-32 sources are taken (code point 0xFEFF, *skip set).
int decode(Converter *c, const unsigned char *in, size_t left, uint32_t *code, bool *skip) {
	*skip = false;
	switch (c->from) {
		case Encoding::Utf8: {
			unsigned char b = in[0];
			int length;
			uint32_t value;
			if (b < 0x80) {
				*code = b;
				return 1;
			} else if (b >= 0xC2 && b <= 0xDF) {
				length = 2;
				value = b & 0x1F;
			} else if (b >= 0xE0 && b <= 0xEF) {
				length = 3;
				value = b & 0x0F;
			} else if (b >= 0xF0 && b <= 0xF4) {
				length = 4;
				value = b & 0x07;
			} else {
				return -1;
			}
			for (int i = 1; i < length; i++) {
				if ((size_t)i >= left)
					return 0;
				if ((in[i] & 0xC0) != 0x80)
					return -1;
				value = (value << 6) | (in[i] & 0x3F);
			}
			if ((length == 3 && value < 0x800) || (length == 4 && (value < 0x10000 || value > 0x10FFFF))
					|| (value >= 0xD800 && value <= 0xDFFF))
				return -1;
			*code = value;
			return length;
		}
		case Encoding::Ascii:
			if (in[0] >= 0x80)
				return -1;
			*code = in[0];
			return 1;
		case Encoding::Latin1:
			*code = in[0];
			return 1;
		case Encoding::Windows1252:
			if (in[0] >= 0x80 && in[0] <= 0x9F) {
				if (!windows_1252_high[in[0] - 0x80])
					return -1;
				*code = windows_1252_high[in[0] - 0x80];
			} else {
				*code = in[0];
			}
			return 1;
		case Encoding::Utf16:
		case Encoding::Utf16Big:
		case Encoding::Utf16Little:
		case Encoding::Ucs2Big:
		case Encoding::Ucs2Little: {
			if (left < 2)
				return 0;
			bool little = c->from == Encoding::Utf16Little || c->from == Encoding::Ucs2Little
				|| (c->from == Encoding::Utf16 && c->source_little);
			uint32_t unit = read16(in, little);
			if (c->from == Encoding::Utf16 && !c->source_order_known) {
				c->source_order_known = true;
				if (unit == 0xFEFF || unit == 0xFFFE) {
					c->source_little = unit == 0xFFFE;
					*skip = true;
					return 2;
				}
			}
			bool surrogates = c->from != Encoding::Ucs2Big && c->from != Encoding::Ucs2Little;
			if (unit >= 0xDC00 && unit <= 0xDFFF)
				return -1;
			if (unit >= 0xD800 && unit <= 0xDBFF) {
				if (!surrogates)
					return -1;
				if (left < 4)
					return 0;
				uint32_t low = read16(in + 2, little);
				if (low < 0xDC00 || low > 0xDFFF)
					return -1;
				*code = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
				return 4;
			}
			*code = unit;
			return 2;
		}
		case Encoding::Utf32:
		case Encoding::Utf32Big:
		case Encoding::Utf32Little: {
			if (left < 4)
				return 0;
			bool little = c->from == Encoding::Utf32Little || (c->from == Encoding::Utf32 && c->source_little);
			uint32_t value = read32(in, little);
			if (c->from == Encoding::Utf32 && !c->source_order_known) {
				c->source_order_known = true;
				if (value == 0xFEFF || value == 0xFFFE0000u) {
					c->source_little = value == 0xFFFE0000u;
					*skip = true;
					return 4;
				}
			}
			if (value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF))
				return -1;
			*code = value;
			return 4;
		}
	}
	return -1;
}

void write16(unsigned char *p, uint32_t unit, bool little) {
	if (little) {
		p[0] = (unsigned char)unit;
		p[1] = (unsigned char)(unit >> 8);
	} else {
		p[0] = (unsigned char)(unit >> 8);
		p[1] = (unsigned char)unit;
	}
}

void write32(unsigned char *p, uint32_t value, bool little) {
	for (int i = 0; i < 4; i++)
		p[little ? i : 3 - i] = (unsigned char)(value >> (8 * i));
}

// Encodes Code: the bytes written, 0 when it does not fit (E2BIG), -1
// when the target cannot hold it.
int encode(Converter *c, uint32_t code, unsigned char *out, size_t left) {
	switch (c->to) {
		case Encoding::Utf8:
			if (code < 0x80) {
				if (left < 1)
					return 0;
				out[0] = (unsigned char)code;
				return 1;
			} else if (code < 0x800) {
				if (left < 2)
					return 0;
				out[0] = (unsigned char)(0xC0 | (code >> 6));
				out[1] = (unsigned char)(0x80 | (code & 0x3F));
				return 2;
			} else if (code < 0x10000) {
				if (left < 3)
					return 0;
				out[0] = (unsigned char)(0xE0 | (code >> 12));
				out[1] = (unsigned char)(0x80 | ((code >> 6) & 0x3F));
				out[2] = (unsigned char)(0x80 | (code & 0x3F));
				return 3;
			} else {
				if (left < 4)
					return 0;
				out[0] = (unsigned char)(0xF0 | (code >> 18));
				out[1] = (unsigned char)(0x80 | ((code >> 12) & 0x3F));
				out[2] = (unsigned char)(0x80 | ((code >> 6) & 0x3F));
				out[3] = (unsigned char)(0x80 | (code & 0x3F));
				return 4;
			}
		case Encoding::Ascii:
		case Encoding::Latin1:
		case Encoding::Windows1252: {
			int byte = -1;
			uint32_t limit = c->to == Encoding::Ascii ? 0x80 : 0x100;
			if (code < limit && !(c->to == Encoding::Windows1252 && code >= 0x80 && code <= 0x9F))
				byte = (int)code;
			else if (c->to == Encoding::Windows1252) {
				for (int i = 0; i < 32; i++) {
					if (windows_1252_high[i] && windows_1252_high[i] == code)
						byte = 0x80 + i;
				}
			}
			if (byte < 0)
				return -1;
			if (left < 1)
				return 0;
			out[0] = (unsigned char)byte;
			return 1;
		}
		case Encoding::Utf16:
		case Encoding::Utf16Big:
		case Encoding::Utf16Little:
		case Encoding::Ucs2Big:
		case Encoding::Ucs2Little: {
			bool little = c->to == Encoding::Utf16Little || c->to == Encoding::Ucs2Little;
			bool ucs2 = c->to == Encoding::Ucs2Big || c->to == Encoding::Ucs2Little;
			size_t mark = (c->to == Encoding::Utf16 && !c->target_mark_written) ? 2 : 0;
			if (code >= 0x10000 && ucs2)
				return -1;
			size_t needed = mark + (code >= 0x10000 ? 4 : 2);
			if (left < needed)
				return 0;
			if (mark) {
				write16(out, 0xFEFF, false);
				c->target_mark_written = true;
			}
			if (code >= 0x10000) {
				uint32_t value = code - 0x10000;
				write16(out + mark, 0xD800 + (value >> 10), little);
				write16(out + mark + 2, 0xDC00 + (value & 0x3FF), little);
			} else {
				write16(out + mark, code, little);
			}
			return (int)needed;
		}
		case Encoding::Utf32:
		case Encoding::Utf32Big:
		case Encoding::Utf32Little: {
			bool little = c->to == Encoding::Utf32Little;
			size_t mark = (c->to == Encoding::Utf32 && !c->target_mark_written) ? 4 : 0;
			if (left < mark + 4)
				return 0;
			if (mark) {
				write32(out, 0xFEFF, false);
				c->target_mark_written = true;
			}
			write32(out + mark, code, little);
			return (int)(mark + 4);
		}
	}
	return -1;
}

} // namespace

extern "C" iconv_t iconv_open(const char *to, const char *from) {
	Converter converter = {};
	bool unused_translit = false, unused_ignore = false;
	if (!parse_name(to, &converter.to, &converter.translit, &converter.ignore)
			|| !parse_name(from, &converter.from, &unused_translit, &unused_ignore)) {
		errno = EINVAL;
		return (iconv_t)-1;
	}
	auto made = static_cast<Converter *>(malloc(sizeof(Converter)));
	if (!made) {
		errno = ENOMEM;
		return (iconv_t)-1;
	}
	*made = converter;
	return made;
}

extern "C" size_t iconv(iconv_t handle, char **in, size_t *in_left, char **out, size_t *out_left) {
	if (handle == (iconv_t)-1 || !handle) {
		errno = EBADF;
		return (size_t)-1;
	}
	auto c = static_cast<Converter *>(handle);
	// No input: return to the initial state (a mark is written again).
	if (!in || !*in) {
		c->source_order_known = false;
		c->source_little = false;
		c->target_mark_written = false;
		return 0;
	}
	size_t irreversible = 0;
	while (*in_left) {
		auto source = reinterpret_cast<const unsigned char *>(*in);
		uint32_t code;
		bool skip;
		int used = decode(c, source, *in_left, &code, &skip);
		if (used == 0) {
			errno = EINVAL;
			return (size_t)-1;
		}
		if (used < 0) {
			errno = EILSEQ;
			return (size_t)-1;
		}
		if (!skip) {
			int written = encode(c, code, reinterpret_cast<unsigned char *>(*out), *out_left);
			bool dropped = false;
			if (written < 0) {
				if (c->ignore) {
					irreversible++;
					written = 0;
					dropped = true;
				} else if (c->translit) {
					written = encode(c, '?', reinterpret_cast<unsigned char *>(*out), *out_left);
					if (written < 0) {
						errno = EILSEQ;
						return (size_t)-1;
					}
					irreversible++;
				} else {
					errno = EILSEQ;
					return (size_t)-1;
				}
			}
			if (written == 0 && !dropped) {
				errno = E2BIG;
				return (size_t)-1;
			}
			*out += written;
			*out_left -= written;
		}
		*in += used;
		*in_left -= used;
	}
	return irreversible;
}

extern "C" int iconv_close(iconv_t handle) {
	if (handle == (iconv_t)-1 || !handle) {
		errno = EBADF;
		return -1;
	}
	free(handle);
	return 0;
}
