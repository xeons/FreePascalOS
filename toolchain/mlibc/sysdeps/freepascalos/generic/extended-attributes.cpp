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

// Extended attributes: no file system of the system keeps them yet
// (TODO.md), so each call fails with ENOTSUP once the file is known to
// exist (ENOENT, EBADF and the like come first, as on Linux).

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/xattr.h>

namespace {

int unsupported_for_path(const char *path, bool follow) {
	struct stat information;
	if ((follow ? stat(path, &information) : lstat(path, &information)) != 0)
		return -1;
	errno = ENOTSUP;
	return -1;
}

int unsupported_for_descriptor(int fd) {
	struct stat information;
	if (fstat(fd, &information) != 0)
		return -1;
	errno = ENOTSUP;
	return -1;
}

} // namespace

extern "C" {

int setxattr(const char *path, const char *, const void *, size_t, int) {
	return unsupported_for_path(path, true);
}

int lsetxattr(const char *path, const char *, const void *, size_t, int) {
	return unsupported_for_path(path, false);
}

int fsetxattr(int fd, const char *, const void *, size_t, int) {
	return unsupported_for_descriptor(fd);
}

ssize_t getxattr(const char *path, const char *, void *, size_t) {
	return unsupported_for_path(path, true);
}

ssize_t lgetxattr(const char *path, const char *, void *, size_t) {
	return unsupported_for_path(path, false);
}

ssize_t fgetxattr(int fd, const char *, void *, size_t) {
	return unsupported_for_descriptor(fd);
}

ssize_t listxattr(const char *path, char *, size_t) {
	return unsupported_for_path(path, true);
}

ssize_t llistxattr(const char *path, char *, size_t) {
	return unsupported_for_path(path, false);
}

ssize_t flistxattr(int fd, char *, size_t) {
	return unsupported_for_descriptor(fd);
}

int removexattr(const char *path, const char *) {
	return unsupported_for_path(path, true);
}

int lremovexattr(const char *path, const char *) {
	return unsupported_for_path(path, false);
}

int fremovexattr(int fd, const char *) {
	return unsupported_for_descriptor(fd);
}

} // extern "C"
