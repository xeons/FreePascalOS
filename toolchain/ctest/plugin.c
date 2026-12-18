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

/* A library ctest loads with dlopen (libctestplugin.so). */

static int calls;

int plugin_add(int a, int b) {
	calls++;
	return a + b;
}

int plugin_calls(void) {
	return calls;
}

int plugin_value = 1234;

/* A library's zeroed data, page aligned: ctest makes it writable and
   executable (as an emulator's recompiler does with its code cache). */
unsigned char plugin_code_cache[4 * 4096] __attribute__((aligned(4096)));

/* Static TLS in a library that is dlopen'ed: initial-exec accesses make
   the linker mark it DF_STATIC_TLS, so ld.so must find room for it in the
   static TLS block of the threads that already run (as for Mesa's drivers
   and MAME 2003-Plus). Its first byte starts at 7. */
__thread __attribute__((tls_model("initial-exec"))) unsigned char plugin_static_tls[512] = {7};

unsigned char *plugin_static_tls_address(void) {
	return plugin_static_tls;
}
