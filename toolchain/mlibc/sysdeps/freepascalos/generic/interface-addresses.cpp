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

// getifaddrs over CallListNetworkInterfaces: one entry for each address
// of each interface (IPv4 first, then IPv6, as the kernel lists them),
// with its netmask from the prefix length and, for IPv4 on a broadcast
// interface, the broadcast address; an interface with no address gets
// one entry with no address, so every interface is listed. The flags
// are Linux's IFF_* bits.

#include "kernel.hpp"
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>

namespace {

// An entry and everything it points to, freed at once.
struct interface_entry {
	struct ifaddrs entry;
	char name[FPOS_NETWORK_INTERFACE_NAME_CAPACITY + 1];
	struct sockaddr_storage address;
	struct sockaddr_storage netmask;
	struct sockaddr_storage broadcast;
};

unsigned int flags_of(const struct fpos_network_interface &interface) {
	unsigned int flags = 0;
	if (interface.flags & FPOS_INTERFACE_FLAG_UP)
		flags |= IFF_UP;
	if (interface.flags & FPOS_INTERFACE_FLAG_RUNNING)
		flags |= IFF_RUNNING;
	if (interface.flags & FPOS_INTERFACE_FLAG_LOOPBACK)
		flags |= IFF_LOOPBACK;
	else
		flags |= IFF_MULTICAST;
	if (interface.flags & FPOS_INTERFACE_FLAG_BROADCAST)
		flags |= IFF_BROADCAST;
	return flags;
}

// Prefix bits set from the top, over Length bytes.
void fill_mask(uint8_t *mask, size_t length, unsigned int prefix) {
	for (size_t i = 0; i < length; i++) {
		unsigned int bits = prefix > 8 ? 8 : prefix;
		mask[i] = bits ? (uint8_t)(0xFF << (8 - bits)) : 0;
		prefix -= bits;
	}
}

void describe(interface_entry *item, const struct fpos_network_interface &interface,
		const struct fpos_interface_address *address) {
	memcpy(item->name, interface.name, FPOS_NETWORK_INTERFACE_NAME_CAPACITY);
	item->name[FPOS_NETWORK_INTERFACE_NAME_CAPACITY] = 0;
	item->entry.ifa_name = item->name;
	item->entry.ifa_flags = flags_of(interface);
	if (!address)
		return;
	if (address->family == FPOS_ADDRESS_FAMILY_IPV4) {
		auto in = reinterpret_cast<struct sockaddr_in *>(&item->address);
		in->sin_family = AF_INET;
		memcpy(&in->sin_addr, address->address, 4);
		auto mask = reinterpret_cast<struct sockaddr_in *>(&item->netmask);
		mask->sin_family = AF_INET;
		fill_mask(reinterpret_cast<uint8_t *>(&mask->sin_addr), 4, address->prefix_length);
		item->entry.ifa_addr = reinterpret_cast<struct sockaddr *>(in);
		item->entry.ifa_netmask = reinterpret_cast<struct sockaddr *>(mask);
		if (interface.flags & FPOS_INTERFACE_FLAG_BROADCAST) {
			auto broadcast = reinterpret_cast<struct sockaddr_in *>(&item->broadcast);
			broadcast->sin_family = AF_INET;
			uint32_t host_bits = address->prefix_length >= 32 ? 0 : (0xFFFFFFFFu >> address->prefix_length);
			uint32_t value;
			memcpy(&value, address->address, 4);
			value |= htonl(host_bits);
			memcpy(&broadcast->sin_addr, &value, 4);
			item->entry.ifa_broadaddr = reinterpret_cast<struct sockaddr *>(broadcast);
		}
	} else {
		auto in6 = reinterpret_cast<struct sockaddr_in6 *>(&item->address);
		in6->sin6_family = AF_INET6;
		memcpy(&in6->sin6_addr, address->address, 16);
		// A link-local address is only meaningful on its interface.
		if (address->address[0] == 0xFE && (address->address[1] & 0xC0) == 0x80)
			in6->sin6_scope_id = interface.index;
		auto mask = reinterpret_cast<struct sockaddr_in6 *>(&item->netmask);
		mask->sin6_family = AF_INET6;
		fill_mask(reinterpret_cast<uint8_t *>(&mask->sin6_addr), 16, address->prefix_length);
		item->entry.ifa_addr = reinterpret_cast<struct sockaddr *>(in6);
		item->entry.ifa_netmask = reinterpret_cast<struct sockaddr *>(mask);
	}
}

} // namespace

extern "C" int getifaddrs(struct ifaddrs **list) {
	*list = nullptr;
	long capacity = 8;
	struct fpos_network_interface *interfaces = nullptr;
	long count;
	for (;;) {
		free(interfaces);
		interfaces = static_cast<struct fpos_network_interface *>(
			calloc(capacity, sizeof(struct fpos_network_interface)));
		if (!interfaces) {
			errno = ENOMEM;
			return -1;
		}
		count = fpos::call(FPOS_CALL_LIST_NETWORK_INTERFACES, interfaces, capacity);
		if (count < 0) {
			free(interfaces);
			errno = (int)-count;
			return -1;
		}
		if (count <= capacity)
			break;
		capacity = count;
	}
	struct ifaddrs *head = nullptr;
	struct ifaddrs **tail = &head;
	for (long i = 0; i < count; i++) {
		const struct fpos_network_interface &interface = interfaces[i];
		unsigned int addresses = interface.address_count;
		if (addresses > FPOS_MAXIMUM_INTERFACE_ADDRESSES)
			addresses = FPOS_MAXIMUM_INTERFACE_ADDRESSES;
		unsigned int entries = addresses ? addresses : 1;
		for (unsigned int a = 0; a < entries; a++) {
			auto item = static_cast<interface_entry *>(calloc(1, sizeof(interface_entry)));
			if (!item) {
				freeifaddrs(head);
				free(interfaces);
				errno = ENOMEM;
				return -1;
			}
			describe(item, interface, addresses ? &interface.addresses[a] : nullptr);
			*tail = &item->entry;
			tail = &item->entry.ifa_next;
		}
	}
	free(interfaces);
	*list = head;
	return 0;
}

extern "C" void freeifaddrs(struct ifaddrs *list) {
	while (list) {
		struct ifaddrs *next = list->ifa_next;
		// The entry is the first member of its block.
		free(list);
		list = next;
	}
}
