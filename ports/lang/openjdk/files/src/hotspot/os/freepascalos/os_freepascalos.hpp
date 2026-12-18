/*
 * Copyright (c) 1999, 2023, Oracle and/or its affiliates. All rights reserved.
 * DO NOT ALTER OR REMOVE COPYRIGHT NOTICES OR THIS FILE HEADER.
 *
 * This code is free software; you can redistribute it and/or modify it
 * under the terms of the GNU General Public License version 2 only, as
 * published by the Free Software Foundation.
 *
 * This code is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
 * FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License
 * version 2 for more details (a copy is included in the LICENSE file that
 * accompanied this code).
 *
 * You should have received a copy of the GNU General Public License version
 * 2 along with this work; if not, write to the Free Software Foundation,
 * Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301 USA.
 *
 * Please contact Oracle, 500 Oracle Parkway, Redwood Shores, CA 94065 USA
 * or visit www.oracle.com if you need additional information or have any
 * questions.
 *
 */

#ifndef OS_FREEPASCALOS_OS_FREEPASCALOS_HPP
#define OS_FREEPASCALOS_OS_FREEPASCALOS_HPP

#include "runtime/os.hpp"

// os::FreePascalOS: what the VM needs of FreePascalOS beyond POSIX.

class os::FreePascalOS {
  friend class os;



 protected:

  static physical_memory_size_type _physical_memory;
  static pthread_t _main_thread;

  static bool available_memory(physical_memory_size_type& value);
  static bool free_memory(physical_memory_size_type& value);
  static physical_memory_size_type physical_memory() { return _physical_memory; }
  static void initialize_system_info();

  static bool hugetlbfs_sanity_check(bool warn, size_t page_size);

 public:

  static void init_thread_fpu_state();
  static pthread_t main_thread(void)                                { return _main_thread; }

  static pid_t gettid();

  static intptr_t* ucontext_get_sp(const ucontext_t* uc);
  static intptr_t* ucontext_get_fp(const ucontext_t* uc);

  static bool get_frame_at_stack_banging_point(JavaThread* thread, ucontext_t* uc, frame* fr);

  // Real-time clock functions
  static void clock_init(void);

  static void *dlopen_helper(const char *path, int mode, char *ebuf, int ebuflen);

  // Stack repair handling

  // none present

 public:
  static void print_uptime_info(outputStream* st);
};

#endif // OS_FREEPASCALOS_OS_FREEPASCALOS_HPP
