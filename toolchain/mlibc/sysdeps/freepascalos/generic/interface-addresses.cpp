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
//
// And Linux's interface requests (ioctl on any socket, struct ifreq):
// SIOCGIFCONF (the interfaces with an IPv4 address), SIOCGIFNAME,
// SIOCGIFINDEX, SIOCGIFFLAGS, SIOCGIFMTU, SIOCGIFADDR, SIOCGIFNETMASK,
// SIOCGIFBRDADDR and SIOCGIFHWADDR, over the same list.

#include "kernel.hpp"
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_arp.h>
#include <sys/ioctl.h>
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

// The interfaces (calloc'd, *count of them), or null with errno set.
struct fpos_network_interface *list_interfaces(long *count) {
	long capacity = 8;
	struct fpos_network_interface *interfaces = nullptr;
	for (;;) {
		free(interfaces);
		interfaces = static_cast<struct fpos_network_interface *>(
			calloc(capacity, sizeof(struct fpos_network_interface)));
		if (!interfaces) {
			errno = ENOMEM;
			return nullptr;
		}
		*count = fpos::call(FPOS_CALL_LIST_NETWORK_INTERFACES, interfaces, capacity);
		if (*count < 0) {
			free(interfaces);
			errno = (int)-*count;
			return nullptr;
		}
		if (*count <= capacity)
			return interfaces;
		capacity = *count;
	}
}

// The interface's IPv4 address, or null.
const struct fpos_interface_address *ipv4_address_of(const struct fpos_network_interface &interface) {
	unsigned int count = interface.address_count;
	if (count > FPOS_MAXIMUM_INTERFACE_ADDRESSES)
		count = FPOS_MAXIMUM_INTERFACE_ADDRESSES;
	for (unsigned int i = 0; i < count; i++) {
		if (interface.addresses[i].family == FPOS_ADDRESS_FAMILY_IPV4)
			return &interface.addresses[i];
	}
	return nullptr;
}

void set_ipv4(struct sockaddr *target, const uint8_t *address) {
	auto in = reinterpret_cast<struct sockaddr_in *>(target);
	memset(in, 0, sizeof(*in));
	in->sin_family = AF_INET;
	memcpy(&in->sin_addr, address, 4);
}

void copy_name(char *target, const struct fpos_network_interface &interface) {
	size_t length = strnlen(interface.name, FPOS_NETWORK_INTERFACE_NAME_CAPACITY);
	if (length >= IFNAMSIZ)
		length = IFNAMSIZ - 1;
	memcpy(target, interface.name, length);
	target[length] = 0;
}

bool same_name(const char *name, const struct fpos_network_interface &interface) {
	char own[IFNAMSIZ];
	copy_name(own, interface);
	return strncmp(name, own, IFNAMSIZ) == 0;
}

// SIOCGIFCONF: an entry for each interface with an IPv4 address (as
// Linux, which lists IPv4 only); with no buffer, the length needed.
int list_configuration(struct ifconf *configuration, struct fpos_network_interface *interfaces, long count) {
	int needed = 0;
	for (long i = 0; i < count; i++) {
		if (ipv4_address_of(interfaces[i]))
			needed += sizeof(struct ifreq);
	}
	if (!configuration->ifc_req) {
		configuration->ifc_len = needed;
		return 0;
	}
	int written = 0;
	for (long i = 0; i < count; i++) {
		const struct fpos_interface_address *address = ipv4_address_of(interfaces[i]);
		if (!address)
			continue;
		if (written + (int)sizeof(struct ifreq) > configuration->ifc_len)
			break;
		struct ifreq *entry = reinterpret_cast<struct ifreq *>(configuration->ifc_buf + written);
		memset(entry, 0, sizeof(*entry));
		copy_name(entry->ifr_name, interfaces[i]);
		set_ipv4(&entry->ifr_addr, address->address);
		written += sizeof(struct ifreq);
	}
	configuration->ifc_len = written;
	return 0;
}

// One interface's request, by name (SIOCGIFNAME: by index).
int answer_request(unsigned long request, struct ifreq *item, const struct fpos_network_interface &interface) {
	const struct fpos_interface_address *address = ipv4_address_of(interface);
	switch (request) {
		case SIOCGIFNAME:
			copy_name(item->ifr_name, interface);
			return 0;
		case SIOCGIFINDEX:
			item->ifr_ifindex = (int)interface.index;
			return 0;
		case SIOCGIFFLAGS:
			item->ifr_flags = (short)flags_of(interface);
			return 0;
		case SIOCGIFMTU:
			item->ifr_mtu = (int)interface.mtu;
			return 0;
		case SIOCGIFADDR:
			if (!address)
				return EADDRNOTAVAIL;
			set_ipv4(&item->ifr_addr, address->address);
			return 0;
		case SIOCGIFNETMASK: {
			if (!address)
				return EADDRNOTAVAIL;
			uint8_t mask[4];
			fill_mask(mask, 4, address->prefix_length);
			set_ipv4(&item->ifr_netmask, mask);
			return 0;
		}
		case SIOCGIFBRDADDR: {
			if (!address || !(interface.flags & FPOS_INTERFACE_FLAG_BROADCAST))
				return EADDRNOTAVAIL;
			uint32_t host_bits = address->prefix_length >= 32 ? 0 : (0xFFFFFFFFu >> address->prefix_length);
			uint32_t value;
			memcpy(&value, address->address, 4);
			value |= htonl(host_bits);
			set_ipv4(&item->ifr_broadaddr, reinterpret_cast<const uint8_t *>(&value));
			return 0;
		}
		case SIOCGIFHWADDR: {
			memset(&item->ifr_hwaddr, 0, sizeof(item->ifr_hwaddr));
			item->ifr_hwaddr.sa_family =
				(interface.flags & FPOS_INTERFACE_FLAG_LOOPBACK) ? ARPHRD_LOOPBACK : ARPHRD_ETHER;
			size_t length = interface.hardware_address_length;
			if (length > sizeof(item->ifr_hwaddr.sa_data))
				length = sizeof(item->ifr_hwaddr.sa_data);
			memcpy(item->ifr_hwaddr.sa_data, interface.hardware_address, length);
			return 0;
		}
	}
	return EINVAL;
}

} // namespace

namespace fpos {

bool is_interface_request(unsigned long request) {
	switch (request) {
		case SIOCGIFCONF:
		case SIOCGIFNAME:
		case SIOCGIFINDEX:
		case SIOCGIFFLAGS:
		case SIOCGIFMTU:
		case SIOCGIFADDR:
		case SIOCGIFNETMASK:
		case SIOCGIFBRDADDR:
		case SIOCGIFHWADDR:
			return true;
	}
	return false;
}

// The answer to an interface request (an errno, 0 for success).
int interface_request(int fd, unsigned long request, void *arg) {
	if (fpos::call(FPOS_CALL_GET_HANDLE_KIND, fd) != FPOS_HANDLE_KIND_SOCKET)
		return ENOTTY;
	if (!arg)
		return EFAULT;
	long count;
	struct fpos_network_interface *interfaces = list_interfaces(&count);
	if (!interfaces)
		return errno;
	int result = ENODEV;
	if (request == SIOCGIFCONF) {
		result = list_configuration(static_cast<struct ifconf *>(arg), interfaces, count);
	} else {
		auto item = static_cast<struct ifreq *>(arg);
		for (long i = 0; i < count; i++) {
			bool match = request == SIOCGIFNAME ? (int)interfaces[i].index == item->ifr_ifindex
				: same_name(item->ifr_name, interfaces[i]);
			if (match) {
				result = answer_request(request, item, interfaces[i]);
				break;
			}
		}
	}
	free(interfaces);
	return result;
}

} // namespace fpos

extern "C" int getifaddrs(struct ifaddrs **list) {
	*list = nullptr;
	long count;
	struct fpos_network_interface *interfaces = list_interfaces(&count);
	if (!interfaces)
		return -1;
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
