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

// pthread_getattr_np, glibc's way of asking for a running thread's
// attributes (its stack above all: where it is and how big, the guard
// size, detached or joinable). mlibc keeps it in the linux option; the
// bsd option's pthread_attr_get_np knows the same, including the main
// thread's stack (found with CallQueryMemory). The difference is the
// attributes object: glibc's call initializes it, FreeBSD's fills one
// the caller initialized. pthread.h declares it for every option.

#include <pthread.h>
#include <pthread_np.h>

extern "C" int pthread_getattr_np(pthread_t thread, pthread_attr_t *attributes) {
	int e = pthread_attr_init(attributes);
	if (e)
		return e;
	e = pthread_attr_get_np(thread, attributes);
	if (e)
		pthread_attr_destroy(attributes);
	return e;
}
