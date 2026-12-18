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

// sysconf's _SC_LEVEL*_CACHE_* names: the processor's caches as the
// processor describes them. On x86-64 CPUID's deterministic cache
// parameters (leaf 4 on Intel, 0x8000001D on AMD): one subleaf per
// cache, with its level, kind (data, instruction or unified), line
// size, partitions, ways and sets. 0 for a cache the processor does not
// describe or have, as glibc gives.

#include <unistd.h>

#include "kernel.hpp"

#if defined(__x86_64__)
#include <cpuid.h>
#endif

namespace {

enum class cache_kind { data = 1, instruction = 2, unified = 3 };

struct cache_description {
	long size;
	long ways;
	long line_size;
};

#if defined(__x86_64__)
// The cache parameter leaf this processor has, or 0.
unsigned int cache_leaf() {
	unsigned int eax, ebx, ecx, edx;
	if (!__get_cpuid(0, &eax, &ebx, &ecx, &edx))
		return 0;
	unsigned int highest = eax;
	bool amd = ebx == 0x68747541; // "Auth"enticAMD
	if (!amd)
		return highest >= 4 ? 4 : 0;
	// AMD: with topology extensions (CPUID 0x80000001 ECX bit 22).
	if (__get_cpuid(0x80000000, &eax, &ebx, &ecx, &edx) && eax >= 0x8000001D &&
	    __get_cpuid(0x80000001, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 22)))
		return 0x8000001D;
	return 0;
}

bool find_cache(int level, bool instruction, cache_description *found) {
	unsigned int leaf = cache_leaf();
	if (leaf == 0)
		return false;
	for (unsigned int index = 0; index < 16; index++) {
		unsigned int eax, ebx, ecx, edx;
		__cpuid_count(leaf, index, eax, ebx, ecx, edx);
		auto kind = static_cast<cache_kind>(eax & 0x1F);
		if ((eax & 0x1F) == 0)
			break;
		if ((int)((eax >> 5) & 0x7) != level)
			continue;
		bool wanted = instruction ? kind == cache_kind::instruction
			: (level == 1 ? kind == cache_kind::data : kind != cache_kind::instruction);
		if (!wanted)
			continue;
		long line_size = (ebx & 0xFFF) + 1;
		long partitions = ((ebx >> 12) & 0x3FF) + 1;
		long ways = ((ebx >> 22) & 0x3FF) + 1;
		long sets = (long)ecx + 1;
		found->size = ways * partitions * line_size * sets;
		found->ways = ways;
		found->line_size = line_size;
		return true;
	}
	return false;
}
#else
bool find_cache(int, bool, cache_description *) {
	return false;
}
#endif

} // namespace

namespace fpos {

bool is_cache_name(int name) {
	return name >= _SC_LEVEL1_ICACHE_SIZE && name <= _SC_LEVEL4_CACHE_LINESIZE;
}

long cache_parameter(int name) {
	// Three names per cache, in the order L1 instruction, L1 data, L2,
	// L3, L4; each as size, associativity, line size.
	int cache = (name - _SC_LEVEL1_ICACHE_SIZE) / 3;
	int field = (name - _SC_LEVEL1_ICACHE_SIZE) % 3;
	int level = cache <= 1 ? 1 : cache;
	cache_description description;
	if (!find_cache(level, cache == 0, &description))
		return 0;
	switch (field) {
		case 0: return description.size;
		case 1: return description.ways;
		default: return description.line_size;
	}
}

} // namespace fpos
