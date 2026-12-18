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

// The mount table (mntent.h). setmntent of /proc/mounts,
// /proc/self/mounts or /etc/mtab reads the caller's mounts from the
// kernel (CallListMounts) into a stream of lines in the fstab format
// ("source mount-point type options 0 0", blanks in a field as \040);
// any other file (/etc/fstab) is opened as it is. getmntent_r reads
// one line of either into a struct mntent.

#include "kernel.hpp"
#include <errno.h>
#include <mntent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

namespace {

bool is_mount_table_path(const char *path) {
	return strcmp(path, "/proc/mounts") == 0 || strcmp(path, "/proc/self/mounts") == 0
		|| strcmp(path, MOUNTED) == 0;
}

// Writes Field with blanks, tabs, new lines and backslashes as octal
// escapes, as Linux's /proc/mounts does.
void write_escaped(FILE *stream, const char *field) {
	if (!*field) {
		fputs("none", stream);
		return;
	}
	for (const char *c = field; *c; c++) {
		if (*c == ' ' || *c == '\t' || *c == '\n' || *c == '\\')
			fprintf(stream, "\\%03o", (unsigned char)*c);
		else
			fputc(*c, stream);
	}
}

// The caller's mounts as a stream of fstab lines.
FILE *open_mount_table() {
	char *text = nullptr;
	size_t length = 0;
	FILE *writer = open_memstream(&text, &length);
	if (!writer)
		return nullptr;
	struct fpos_mount_information info;
	for (long index = 0;; index++) {
		memset(&info, 0, sizeof(info));
		long result = fpos::call(FPOS_CALL_LIST_MOUNTS, index, &info);
		if (result <= 0)
			break;
		write_escaped(writer, info.source);
		fputc(' ', writer);
		write_escaped(writer, info.mount_point);
		fputc(' ', writer);
		write_escaped(writer, info.file_system_type);
		fputc(' ', writer);
		write_escaped(writer, info.options);
		fputs(" 0 0\n", writer);
	}
	if (fclose(writer) != 0) {
		free(text);
		return nullptr;
	}
	// A memory stream over the text, which goes with it at fclose.
	struct table_cookie {
		char *text;
		size_t length;
		size_t position;
	};
	auto cookie = static_cast<table_cookie *>(malloc(sizeof(table_cookie)));
	if (!cookie) {
		free(text);
		return nullptr;
	}
	cookie->text = text;
	cookie->length = length;
	cookie->position = 0;
	cookie_io_functions_t functions = {};
	functions.read = [](void *c, char *buffer, size_t size) -> ssize_t {
		auto table = static_cast<table_cookie *>(c);
		size_t left = table->length - table->position;
		if (size > left)
			size = left;
		memcpy(buffer, table->text + table->position, size);
		table->position += size;
		return (ssize_t)size;
	};
	// Seekable, as a file: programs read the table twice (rewind).
	functions.seek = [](void *c, off_t *offset, int whence) -> int {
		auto table = static_cast<table_cookie *>(c);
		off_t base = whence == SEEK_SET ? 0 : whence == SEEK_CUR ? (off_t)table->position : (off_t)table->length;
		off_t target = base + *offset;
		if (target < 0 || (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END)) {
			errno = EINVAL;
			return -1;
		}
		table->position = (size_t)target > table->length ? table->length : (size_t)target;
		*offset = (off_t)table->position;
		return 0;
	};
	functions.close = [](void *c) -> int {
		auto table = static_cast<table_cookie *>(c);
		free(table->text);
		free(table);
		return 0;
	};
	FILE *stream = fopencookie(cookie, "r", functions);
	if (!stream)
		functions.close(cookie);
	return stream;
}

// Undoes the octal escapes of a field, in place.
void unescape(char *field) {
	char *out = field;
	for (char *in = field; *in;) {
		if (in[0] == '\\' && in[1] >= '0' && in[1] <= '7' && in[2] >= '0' && in[2] <= '7'
				&& in[3] >= '0' && in[3] <= '7') {
			*out++ = (char)(((in[1] - '0') << 6) | ((in[2] - '0') << 3) | (in[3] - '0'));
			in += 4;
		} else {
			*out++ = *in++;
		}
	}
	*out = 0;
}

// The next field of a line (blank separated), or null.
char *next_field(char **cursor) {
	char *c = *cursor;
	while (*c == ' ' || *c == '\t')
		c++;
	if (!*c)
		return nullptr;
	char *start = c;
	while (*c && *c != ' ' && *c != '\t')
		c++;
	if (*c)
		*c++ = 0;
	*cursor = c;
	return start;
}

} // namespace

FILE *setmntent(const char *path, const char *mode) {
	if (is_mount_table_path(path) && mode && mode[0] == 'r' && !strchr(mode, '+'))
		return open_mount_table();
	return fopen(path, mode);
}

struct mntent *getmntent_r(FILE *stream, struct mntent *entry, char *line, int capacity) {
	while (fgets(line, capacity, stream)) {
		size_t length = strlen(line);
		if (length && line[length - 1] == '\n')
			line[length - 1] = 0;
		else if (!feof(stream)) {
			// Too long for the buffer: skip the rest of the line.
			int c;
			while ((c = fgetc(stream)) != EOF && c != '\n') {
			}
			continue;
		}
		char *cursor = line;
		char *source = next_field(&cursor);
		if (!source || source[0] == '#')
			continue;
		char *directory = next_field(&cursor);
		char *type = next_field(&cursor);
		char *options = next_field(&cursor);
		char *frequency = next_field(&cursor);
		char *pass = next_field(&cursor);
		if (!directory || !type)
			continue;
		unescape(source);
		unescape(directory);
		unescape(type);
		entry->mnt_fsname = source;
		entry->mnt_dir = directory;
		entry->mnt_type = type;
		if (options) {
			unescape(options);
			entry->mnt_opts = options;
		} else {
			entry->mnt_opts = const_cast<char *>("");
		}
		entry->mnt_freq = frequency ? atoi(frequency) : 0;
		entry->mnt_passno = pass ? atoi(pass) : 0;
		return entry;
	}
	return nullptr;
}

struct mntent *getmntent(FILE *stream) {
	static struct mntent entry;
	static char line[4096];
	return getmntent_r(stream, &entry, line, sizeof(line));
}

int addmntent(FILE *stream, const struct mntent *entry) {
	if (fseek(stream, 0, SEEK_END) != 0)
		return 1;
	write_escaped(stream, entry->mnt_fsname);
	fputc(' ', stream);
	write_escaped(stream, entry->mnt_dir);
	fputc(' ', stream);
	write_escaped(stream, entry->mnt_type);
	fputc(' ', stream);
	write_escaped(stream, entry->mnt_opts);
	return fprintf(stream, " %d %d\n", entry->mnt_freq, entry->mnt_passno) < 0 ? 1 : 0;
}

int endmntent(FILE *stream) {
	if (stream)
		fclose(stream);
	return 1;
}

char *hasmntopt(const struct mntent *entry, const char *option) {
	size_t length = strlen(option);
	for (char *c = entry->mnt_opts; c && *c;) {
		if (strncmp(c, option, length) == 0 && (c[length] == 0 || c[length] == ',' || c[length] == '='))
			return c;
		c = strchr(c, ',');
		if (c)
			c++;
	}
	return nullptr;
}
