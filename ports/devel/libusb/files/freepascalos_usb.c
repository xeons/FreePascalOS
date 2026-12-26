/*
 * libusb's FreePascalOS back end
 * Copyright (C) 2026 Brandon Scott
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA
 */

/*
 * USB devices through /dev/usb (docs/architecture/driver-framework-user-
 * mode-u3.md, "Raw access"): the list of devices and their descriptors
 * come from /dev/usb; a device's interfaces are opened one by one
 * (FPOS_CONTROL_USB_RAW_OPEN), each a USB interface grant with its own
 * bus ring, the one a user-mode driver host uses. Transfers are ring
 * entries, their data in the ring's pool (4 KiB a slot: a longer bulk
 * or interrupt transfer goes as consecutive pieces); a thread per open
 * device takes the completions and hands them to libusb's event loop
 * (usbi_signal_transfer_completion).
 *
 * libusb_open opens the first interface it can, for control transfers
 * (the kernel lets an interface's grant read the device's descriptors
 * and send class and vendor requests to its interface);
 * libusb_claim_interface opens the interface asked for. A program that
 * is not root is authorized first by the driver service (port
 * "usbaccess"), by the rules in /etc/drivers/usb-access. An interface a
 * driver has is busy (LIBUSB_ERROR_BUSY): the system's drivers are
 * never detached for a program.
 *
 * Not supported: isochronous transfers, bulk streams, a configuration
 * other than the active one, resetting the device. Hotplug: a thread
 * reads the list every half second.
 */

#include "libusbi.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <freepascalos/abi.h>
#include <freepascalos/syscall.h>

#define BACKEND_USB_PATH "/dev/usb"
#define BACKEND_USB_ACCESS_PORT "usbaccess"
#define BACKEND_SLOT_BYTES 4096
#define BACKEND_SLOTS (FPOS_DRIVER_RING_POOL_BYTES / BACKEND_SLOT_BYTES)
#define BACKEND_MAX_GRANTS 16
#define BACKEND_HOTPLUG_MILLISECONDS 500
#define BACKEND_COMPLETION_WAIT_MILLISECONDS 100
#define BACKEND_ACCESS_TIMEOUT_MILLISECONDS 5000

/* The driver service's port "usbaccess" (Sys.UsbAccess). */
struct usb_access_request {
	uint32_t size;
	uint32_t interface_number;
	char location[32];
};

struct usb_access_reply {
	uint32_t size;
	int32_t status;
};

struct device_priv {
	char location[32];
	uint8_t configuration_value;
	uint8_t interface_count;
	uint8_t interface_numbers[FPOS_USB_RAW_MAXIMUM_INTERFACES];
	unsigned char *configuration;
	size_t configuration_length;
};

struct ring_view {
	volatile uint32_t *producer;
	volatile uint32_t *consumer;
	volatile uint32_t *consumer_sleeping;
	struct fpos_driver_ring_entry *entries;
	uint32_t local;
};

struct outstanding {
	int in_use;
	uint64_t request_id;
	struct usbi_transfer *itransfer;
	int slot;
};

struct grant {
	int in_use;
	int claimed;
	uint8_t number;
	int64_t handle;
	int64_t section;
	int64_t submit_event;
	int64_t complete_event;
	unsigned char *base;
	struct ring_view submission;
	struct ring_view completion;
	struct fpos_grant_usb_description description;
	struct outstanding outstanding[FPOS_DRIVER_RING_ENTRIES];
	int slot_used[BACKEND_SLOTS];
};

struct handle_priv {
	pthread_mutex_t lock;
	pthread_t thread;
	int thread_running;
	volatile int stop;
	uint64_t next_id;
	struct grant grants[BACKEND_MAX_GRANTS];
};

struct transfer_priv {
	struct grant *grant;
	size_t done;
	size_t piece;
	/* The endpoint's wMaxPacketSize (bulk and interrupt): a piece
	   that came back a whole number of packets did not end the
	   transfer, as a host controller goes on to the next packet. */
	size_t max_packet;
	uint64_t request_id;
	int status;
	int cancelled;
};

static pthread_t hotplug_thread;
static int hotplug_running;
static volatile int hotplug_stop;
static int context_count;
static pthread_mutex_t hotplug_lock = PTHREAD_MUTEX_INITIALIZER;

/* --- Kernel calls ------------------------------------------------------- */

/* Location into Target (Size bytes, the rest zero). */
static void copy_location(char *target, const char *location, size_t size)
{
	size_t length = strnlen(location, size - 1);

	memset(target, 0, size);
	memcpy(target, location, length);
}

static long control(int64_t handle, unsigned long code, void *record, unsigned long size)
{
	return fpos_syscall6(FPOS_CALL_CONTROL_HANDLE_WITH_DATA, (long)handle, (long)code, (long)record,
		(long)size, FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT, 0);
}

static void close_handle(int64_t handle)
{
	if (handle >= 0)
		fpos_syscall1(FPOS_CALL_CLOSE, (long)handle);
}

static int libusb_error_of(long status)
{
	switch (-status) {
	case 0: return LIBUSB_SUCCESS;
	case FPOS_ERROR_ACCESS_DENIED:
	case FPOS_ERROR_NOT_PERMITTED: return LIBUSB_ERROR_ACCESS;
	case FPOS_ERROR_NO_DEVICE: return LIBUSB_ERROR_NO_DEVICE;
	case FPOS_ERROR_NOT_FOUND: return LIBUSB_ERROR_NOT_FOUND;
	case FPOS_ERROR_BUSY: return LIBUSB_ERROR_BUSY;
	case FPOS_ERROR_TIMED_OUT: return LIBUSB_ERROR_TIMEOUT;
	case FPOS_ERROR_OVERFLOW: return LIBUSB_ERROR_OVERFLOW;
	case FPOS_ERROR_OUT_OF_MEMORY: return LIBUSB_ERROR_NO_MEM;
	case FPOS_ERROR_UNSUPPORTED: return LIBUSB_ERROR_NOT_SUPPORTED;
	case FPOS_ERROR_INVALID_ARGUMENT: return LIBUSB_ERROR_INVALID_PARAM;
	case FPOS_ERROR_INTERRUPTED: return LIBUSB_ERROR_INTERRUPTED;
	default: return LIBUSB_ERROR_IO;
	}
}

static int64_t open_usb_device(void)
{
	return open(BACKEND_USB_PATH, O_RDONLY | O_CLOEXEC);
}

static int read_list(struct fpos_usb_raw_list *list)
{
	int64_t fd = open_usb_device();
	long result;

	if (fd < 0)
		return LIBUSB_ERROR_NOT_SUPPORTED;
	memset(list, 0, sizeof(*list));
	result = control(fd, FPOS_CONTROL_USB_RAW_LIST, list, sizeof(*list));
	close((int)fd);
	return result < 0 ? libusb_error_of(result) : LIBUSB_SUCCESS;
}

static int read_descriptors(const char *location, uint8_t *device_descriptor, unsigned char **configuration,
	size_t *configuration_length)
{
	size_t capacity = sizeof(struct fpos_usb_raw_descriptor_piece) + FPOS_GRANT_USB_CONFIGURATION_PIECE_BYTES;
	unsigned char *buffer = malloc(capacity);
	struct fpos_usb_raw_descriptor_piece *piece = (struct fpos_usb_raw_descriptor_piece *)buffer;
	unsigned char *data = NULL;
	size_t total = 0;
	uint32_t offset = 0;
	int64_t fd;
	long result;
	int error = LIBUSB_SUCCESS;

	*configuration = NULL;
	*configuration_length = 0;
	if (!buffer)
		return LIBUSB_ERROR_NO_MEM;
	fd = open_usb_device();
	if (fd < 0) {
		free(buffer);
		return LIBUSB_ERROR_NOT_SUPPORTED;
	}
	for (;;) {
		memset(buffer, 0, capacity);
		piece->size = sizeof(*piece);
		piece->offset = offset;
		copy_location(piece->location, location, sizeof(piece->location));
		result = control(fd, FPOS_CONTROL_USB_RAW_READ_DESCRIPTORS, buffer, capacity);
		if (result < 0) {
			error = libusb_error_of(result);
			break;
		}
		if (!data) {
			memcpy(device_descriptor, piece->device_descriptor, LIBUSB_DT_DEVICE_SIZE);
			total = piece->total_length;
			data = malloc(total ? total : 1);
			if (!data) {
				error = LIBUSB_ERROR_NO_MEM;
				break;
			}
		}
		if (piece->total_length != total || piece->length > total - offset) {
			error = LIBUSB_ERROR_IO;
			break;
		}
		memcpy(data + offset, buffer + sizeof(*piece), piece->length);
		offset += piece->length;
		if (piece->length == 0 || offset >= total)
			break;
	}
	close((int)fd);
	free(buffer);
	if (error == LIBUSB_SUCCESS && offset != total)
		error = LIBUSB_ERROR_IO;
	if (error != LIBUSB_SUCCESS) {
		free(data);
		return error;
	}
	*configuration = data;
	*configuration_length = total;
	return LIBUSB_SUCCESS;
}

/* The driver service authorizes this process for the interface. */
static int ask_access(const char *location, uint8_t number)
{
	struct usb_access_request request;
	struct usb_access_reply reply;
	struct fpos_message message;
	int64_t channel;
	int64_t handles[1];
	long result;

	channel = fpos_syscall1(FPOS_CALL_CONNECT_PORT, (long)BACKEND_USB_ACCESS_PORT);
	if (channel < 0)
		return LIBUSB_ERROR_ACCESS;
	memset(&request, 0, sizeof(request));
	request.size = sizeof(request);
	request.interface_number = number;
	copy_location(request.location, location, sizeof(request.location));
	memset(&message, 0, sizeof(message));
	message.data = (uint64_t)(uintptr_t)&request;
	message.length = sizeof(request);
	result = fpos_syscall2(FPOS_CALL_SEND_MESSAGE, (long)channel, (long)&message);
	if (result >= 0) {
		handles[0] = channel;
		result = fpos_syscall4(FPOS_CALL_WAIT_FOR_HANDLES, (long)handles, 1, BACKEND_ACCESS_TIMEOUT_MILLISECONDS, 0);
	}
	if (result >= 0) {
		memset(&reply, 0, sizeof(reply));
		memset(&message, 0, sizeof(message));
		message.data = (uint64_t)(uintptr_t)&reply;
		message.length = sizeof(reply);
		result = fpos_syscall2(FPOS_CALL_RECEIVE_MESSAGE, (long)channel, (long)&message);
		if (result >= 0)
			result = message.length < sizeof(reply) ? -FPOS_ERROR_IO : -(long)reply.status;
	}
	close_handle(channel);
	return result < 0 ? libusb_error_of(result) : LIBUSB_SUCCESS;
}

static long raw_open(const char *location, uint8_t number)
{
	struct fpos_usb_raw_open request;
	int64_t fd = open_usb_device();
	long result;

	if (fd < 0)
		return -FPOS_ERROR_UNSUPPORTED;
	memset(&request, 0, sizeof(request));
	request.size = sizeof(request);
	request.interface_number = number;
	copy_location(request.location, location, sizeof(request.location));
	result = control(fd, FPOS_CONTROL_USB_RAW_OPEN, &request, sizeof(request));
	close((int)fd);
	return result;
}

/* --- Rings (shared/DriverRings.pas) -------------------------------------- */

static void barrier(void)
{
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
}

static void view_ring(unsigned char *base, int completion, struct ring_view *view)
{
	struct fpos_driver_ring_header *header = (struct fpos_driver_ring_header *)base;

	if (completion) {
		view->producer = &header->completion_producer.index;
		view->consumer = &header->completion_consumer.index;
		view->consumer_sleeping = &header->completion_consumer.sleeping;
		view->entries = (struct fpos_driver_ring_entry *)(base + FPOS_DRIVER_RING_COMPLETION_OFFSET);
	} else {
		view->producer = &header->submission_producer.index;
		view->consumer = &header->submission_consumer.index;
		view->consumer_sleeping = &header->submission_consumer.sleeping;
		view->entries = (struct fpos_driver_ring_entry *)(base + FPOS_DRIVER_RING_SUBMISSION_OFFSET);
	}
	view->local = 0;
}

static int header_is_valid(unsigned char *base)
{
	struct fpos_driver_ring_header *header = (struct fpos_driver_ring_header *)base;

	return header->magic == FPOS_DRIVER_RING_MAGIC && header->entry_count == FPOS_DRIVER_RING_ENTRIES &&
		header->entry_bytes == FPOS_DRIVER_RING_ENTRY_BYTES &&
		header->submission_offset == FPOS_DRIVER_RING_SUBMISSION_OFFSET &&
		header->completion_offset == FPOS_DRIVER_RING_COMPLETION_OFFSET &&
		header->pool_offset == FPOS_DRIVER_RING_POOL_OFFSET && header->pool_bytes == FPOS_DRIVER_RING_POOL_BYTES;
}

static int put_entry(struct ring_view *view, const struct fpos_driver_ring_entry *entry)
{
	uint32_t consumer = *view->consumer;
	uint32_t used = view->local - consumer;

	if (used >= FPOS_DRIVER_RING_ENTRIES)
		return 0;
	barrier();
	memcpy(&view->entries[view->local & (FPOS_DRIVER_RING_ENTRIES - 1)], entry, sizeof(*entry));
	barrier();
	view->local++;
	*view->producer = view->local;
	return 1;
}

static int consumer_wants_signal(struct ring_view *view)
{
	barrier();
	return *view->consumer_sleeping != 0;
}

/* 1: taken, 0: empty, -1: the kernel claims more than the ring holds. */
static int take_entry(struct ring_view *view, struct fpos_driver_ring_entry *entry)
{
	uint32_t producer = *view->producer;
	uint32_t available = producer - view->local;

	if (available == 0)
		return 0;
	if (available > FPOS_DRIVER_RING_ENTRIES)
		return -1;
	barrier();
	memcpy(entry, &view->entries[view->local & (FPOS_DRIVER_RING_ENTRIES - 1)], sizeof(*entry));
	barrier();
	view->local++;
	*view->consumer = view->local;
	return 1;
}

static int prepare_to_sleep(struct ring_view *view)
{
	*view->consumer_sleeping = 1;
	barrier();
	if (*view->producer != view->local) {
		*view->consumer_sleeping = 0;
		return 0;
	}
	return 1;
}

/* --- Grants ------------------------------------------------------------------ */

static void close_grant(struct grant *grant)
{
	if (!grant->in_use)
		return;
	if (grant->base)
		fpos_syscall1(FPOS_CALL_FREE_MEMORY, (long)grant->base);
	close_handle(grant->section);
	close_handle(grant->submit_event);
	close_handle(grant->complete_event);
	close_handle(grant->handle);
	memset(grant, 0, sizeof(*grant));
}

static struct grant *find_grant(struct handle_priv *hpriv, uint8_t number)
{
	int index;

	for (index = 0; index < BACKEND_MAX_GRANTS; index++)
		if (hpriv->grants[index].in_use && hpriv->grants[index].number == number)
			return &hpriv->grants[index];
	return NULL;
}

static int open_grant(struct libusb_device_handle *handle, uint8_t number, struct grant **opened)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	struct device_priv *dpriv = usbi_get_device_priv(handle->dev);
	struct fpos_grant_usb_ring ring;
	struct grant *grant = NULL;
	long result;
	int index;

	*opened = find_grant(hpriv, number);
	if (*opened)
		return LIBUSB_SUCCESS;
	for (index = 0; index < BACKEND_MAX_GRANTS; index++)
		if (!hpriv->grants[index].in_use) {
			grant = &hpriv->grants[index];
			break;
		}
	if (!grant)
		return LIBUSB_ERROR_NO_MEM;
	result = raw_open(dpriv->location, number);
	if (result == -FPOS_ERROR_ACCESS_DENIED && getuid() != 0) {
		int asked = ask_access(dpriv->location, number);

		if (asked != LIBUSB_SUCCESS)
			return asked;
		result = raw_open(dpriv->location, number);
	}
	if (result < 0)
		return libusb_error_of(result);
	memset(grant, 0, sizeof(*grant));
	grant->in_use = 1;
	grant->number = number;
	grant->handle = result;
	grant->section = grant->submit_event = grant->complete_event = -1;
	memset(&grant->description, 0, sizeof(grant->description));
	grant->description.size = sizeof(grant->description);
	result = control(grant->handle, FPOS_CONTROL_GRANT_USB_DESCRIBE, &grant->description, sizeof(grant->description));
	if (result >= 0) {
		memset(&ring, 0, sizeof(ring));
		ring.size = sizeof(ring);
		result = control(grant->handle, FPOS_CONTROL_GRANT_USB_OPEN_RING, &ring, sizeof(ring));
	}
	if (result >= 0) {
		grant->section = ring.section;
		grant->submit_event = ring.submit_event;
		grant->complete_event = ring.complete_event;
		if (ring.section_bytes != FPOS_DRIVER_RING_SECTION_BYTES || ring.entry_count != FPOS_DRIVER_RING_ENTRIES)
			result = -FPOS_ERROR_INVALID_ARGUMENT;
	}
	if (result >= 0) {
		result = fpos_syscall4(FPOS_CALL_MAP_HANDLE, (long)grant->section, 0, FPOS_DRIVER_RING_SECTION_BYTES, 0);
		if (result >= 0)
			grant->base = (unsigned char *)result;
	}
	if (result >= 0 && !header_is_valid(grant->base))
		result = -FPOS_ERROR_INVALID_ARGUMENT;
	if (result < 0) {
		close_grant(grant);
		return libusb_error_of(result);
	}
	view_ring(grant->base, 0, &grant->submission);
	view_ring(grant->base, 1, &grant->completion);
	*opened = grant;
	return LIBUSB_SUCCESS;
}

/* The grant's endpoint, NULL if it has not got it. */
static const struct fpos_grant_usb_endpoint *grant_endpoint(struct grant *grant, unsigned char endpoint)
{
	int index;

	for (index = 0; index < grant->description.endpoint_count && index < FPOS_GRANT_USB_MAXIMUM_ENDPOINTS; index++)
		if (grant->description.endpoints[index].address == endpoint)
			return &grant->description.endpoints[index];
	return NULL;
}

static int grant_has_endpoint(struct grant *grant, unsigned char endpoint)
{
	return grant_endpoint(grant, endpoint) != NULL;
}

/* --- Transfers --------------------------------------------------------------- */

/* Puts the next piece of the transfer on its grant's ring (lock held). */
static int submit_piece(struct handle_priv *hpriv, struct usbi_transfer *itransfer)
{
	struct libusb_transfer *transfer = USBI_TRANSFER_TO_LIBUSB_TRANSFER(itransfer);
	struct transfer_priv *tpriv = usbi_get_transfer_priv(itransfer);
	struct grant *grant = tpriv->grant;
	struct fpos_driver_ring_entry entry;
	int unused = -1, slot = -1, index;
	size_t length;
	int is_in = (transfer->endpoint & LIBUSB_ENDPOINT_IN) != 0;

	for (index = 0; index < FPOS_DRIVER_RING_ENTRIES; index++)
		if (!grant->outstanding[index].in_use) {
			unused = index;
			break;
		}
	for (index = 0; index < BACKEND_SLOTS; index++)
		if (!grant->slot_used[index]) {
			slot = index;
			break;
		}
	if (unused < 0 || slot < 0)
		return LIBUSB_ERROR_BUSY;
	memset(&entry, 0, sizeof(entry));
	entry.request_id = ++hpriv->next_id;
	entry.buffer_offset = (uint32_t)slot * BACKEND_SLOT_BYTES;
	if (transfer->type == LIBUSB_TRANSFER_TYPE_CONTROL) {
		struct libusb_control_setup *setup = (struct libusb_control_setup *)transfer->buffer;

		length = libusb_le16_to_cpu(setup->wLength);
		if (length > BACKEND_SLOT_BYTES)
			return LIBUSB_ERROR_INVALID_PARAM;
		entry.operation = FPOS_DRIVER_USB_CONTROL;
		memcpy(&entry.code, transfer->buffer, LIBUSB_CONTROL_SETUP_SIZE);
		is_in = (setup->bmRequestType & LIBUSB_ENDPOINT_IN) != 0;
		if (!is_in && length)
			memcpy(grant->base + FPOS_DRIVER_RING_POOL_OFFSET + entry.buffer_offset,
				transfer->buffer + LIBUSB_CONTROL_SETUP_SIZE, length);
	} else {
		length = (size_t)transfer->length - tpriv->done;
		if (length > BACKEND_SLOT_BYTES)
			length = BACKEND_SLOT_BYTES;
		if (transfer->type == LIBUSB_TRANSFER_TYPE_BULK)
			entry.operation = is_in ? FPOS_DRIVER_USB_BULK_IN : FPOS_DRIVER_USB_BULK_OUT;
		else
			entry.operation = is_in ? FPOS_DRIVER_USB_INTERRUPT_IN : FPOS_DRIVER_USB_INTERRUPT_OUT;
		entry.code = transfer->endpoint;
		if (!is_in && length)
			memcpy(grant->base + FPOS_DRIVER_RING_POOL_OFFSET + entry.buffer_offset,
				transfer->buffer + tpriv->done, length);
	}
	entry.buffer_length = (uint32_t)length;
	if (!put_entry(&grant->submission, &entry))
		return LIBUSB_ERROR_BUSY;
	if (consumer_wants_signal(&grant->submission))
		fpos_syscall1(FPOS_CALL_SET_EVENT, (long)grant->submit_event);
	grant->slot_used[slot] = 1;
	grant->outstanding[unused].in_use = 1;
	grant->outstanding[unused].request_id = entry.request_id;
	grant->outstanding[unused].itransfer = itransfer;
	grant->outstanding[unused].slot = slot;
	tpriv->piece = length;
	tpriv->request_id = entry.request_id;
	return LIBUSB_SUCCESS;
}

static int status_of(int status)
{
	switch (status) {
	case FPOS_ERROR_NONE: return LIBUSB_TRANSFER_COMPLETED;
	case FPOS_ERROR_BUSY: return LIBUSB_TRANSFER_STALL;
	case FPOS_ERROR_TIMED_OUT: return LIBUSB_TRANSFER_TIMED_OUT;
	case FPOS_ERROR_NO_DEVICE: return LIBUSB_TRANSFER_NO_DEVICE;
	case FPOS_ERROR_INTERRUPTED: return LIBUSB_TRANSFER_CANCELLED;
	case FPOS_ERROR_OVERFLOW: return LIBUSB_TRANSFER_OVERFLOW;
	default: return LIBUSB_TRANSFER_ERROR;
	}
}

/* One completion of a grant (lock held). */
static void take_completion(struct handle_priv *hpriv, struct grant *grant, const struct fpos_driver_ring_entry *entry)
{
	struct usbi_transfer *itransfer = NULL;
	struct libusb_transfer *transfer;
	struct transfer_priv *tpriv;
	size_t moved = 0;
	int slot = -1, index, is_in, finished = 1;

	for (index = 0; index < FPOS_DRIVER_RING_ENTRIES; index++)
		if (grant->outstanding[index].in_use && grant->outstanding[index].request_id == entry->request_id) {
			itransfer = grant->outstanding[index].itransfer;
			slot = grant->outstanding[index].slot;
			grant->outstanding[index].in_use = 0;
			break;
		}
	if (!itransfer)
		return;
	transfer = USBI_TRANSFER_TO_LIBUSB_TRANSFER(itransfer);
	tpriv = usbi_get_transfer_priv(itransfer);
	if (entry->status == FPOS_ERROR_NONE && entry->value > 0) {
		moved = (size_t)entry->value;
		if (moved > tpriv->piece)
			moved = tpriv->piece;
	}
	if (transfer->type == LIBUSB_TRANSFER_TYPE_CONTROL) {
		struct libusb_control_setup *setup = (struct libusb_control_setup *)transfer->buffer;

		is_in = (setup->bmRequestType & LIBUSB_ENDPOINT_IN) != 0;
		if (is_in && moved)
			memcpy(transfer->buffer + LIBUSB_CONTROL_SETUP_SIZE,
				grant->base + FPOS_DRIVER_RING_POOL_OFFSET + (size_t)slot * BACKEND_SLOT_BYTES, moved);
		itransfer->transferred = (int)moved;
	} else {
		is_in = (transfer->endpoint & LIBUSB_ENDPOINT_IN) != 0;
		if (is_in && moved)
			memcpy(transfer->buffer + tpriv->done,
				grant->base + FPOS_DRIVER_RING_POOL_OFFSET + (size_t)slot * BACKEND_SLOT_BYTES, moved);
		tpriv->done += moved;
		itransfer->transferred = (int)tpriv->done;
		/* The next piece, unless it ended short or failed. An IN piece
		   ends short only at a short packet: the kernel reads a bulk
		   IN endpoint ahead in reads of its own size (1024 bytes), so
		   fewer bytes than asked that are whole packets go on. */
		if (entry->status == FPOS_ERROR_NONE && tpriv->done < (size_t)transfer->length && !tpriv->cancelled &&
		    (moved == tpriv->piece ||
		     (is_in && moved > 0 && tpriv->max_packet > 0 && moved % tpriv->max_packet == 0))) {
			grant->slot_used[slot] = 0;
			slot = -1;
			if (submit_piece(hpriv, itransfer) == LIBUSB_SUCCESS)
				finished = 0;
		}
	}
	if (slot >= 0)
		grant->slot_used[slot] = 0;
	if (!finished)
		return;
	tpriv->status = entry->status;
	tpriv->request_id = 0;
	usbi_signal_transfer_completion(itransfer);
}

static void *completion_thread(void *argument)
{
	struct handle_priv *hpriv = argument;
	struct fpos_driver_ring_entry entry;
	int64_t events[BACKEND_MAX_GRANTS];
	int count, index, sleep;

	while (!hpriv->stop) {
		pthread_mutex_lock(&hpriv->lock);
		for (index = 0; index < BACKEND_MAX_GRANTS; index++) {
			struct grant *grant = &hpriv->grants[index];

			if (!grant->in_use)
				continue;
			while (take_entry(&grant->completion, &entry) == 1)
				take_completion(hpriv, grant, &entry);
		}
		count = 0;
		sleep = 1;
		for (index = 0; index < BACKEND_MAX_GRANTS; index++) {
			struct grant *grant = &hpriv->grants[index];

			if (!grant->in_use)
				continue;
			if (!prepare_to_sleep(&grant->completion))
				sleep = 0;
			events[count++] = grant->complete_event;
		}
		pthread_mutex_unlock(&hpriv->lock);
		if (!sleep)
			continue;
		if (count == 0)
			usleep(BACKEND_COMPLETION_WAIT_MILLISECONDS * 1000);
		else
			fpos_syscall4(FPOS_CALL_WAIT_FOR_HANDLES, (long)events, count, BACKEND_COMPLETION_WAIT_MILLISECONDS, 0);
		pthread_mutex_lock(&hpriv->lock);
		for (index = 0; index < BACKEND_MAX_GRANTS; index++)
			if (hpriv->grants[index].in_use)
				*hpriv->grants[index].completion.consumer_sleeping = 0;
		pthread_mutex_unlock(&hpriv->lock);
	}
	return NULL;
}

/* --- Devices ---------------------------------------------------------------- */

static uint8_t libusb_speed_of(uint8_t speed)
{
	switch (speed) {
	case 1: return LIBUSB_SPEED_FULL;
	case 2: return LIBUSB_SPEED_LOW;
	case 3: return LIBUSB_SPEED_HIGH;
	case 4: return LIBUSB_SPEED_SUPER;
	case 5: return LIBUSB_SPEED_SUPER_PLUS;
	default: return LIBUSB_SPEED_UNKNOWN;
	}
}

/* "1-2.4": bus 1, the last port 4. */
static void place_of(const char *location, uint8_t *bus, uint8_t *port)
{
	const char *last;

	*bus = (uint8_t)strtoul(location, NULL, 10);
	last = strrchr(location, '.');
	if (!last)
		last = strchr(location, '-');
	*port = last ? (uint8_t)strtoul(last + 1, NULL, 10) : 0;
}

static int add_device(struct libusb_context *ctx, const struct fpos_usb_raw_device *raw)
{
	struct libusb_device *dev;
	struct device_priv *dpriv;
	uint8_t descriptor[LIBUSB_DT_DEVICE_SIZE];
	int error, index;

	dev = usbi_alloc_device(ctx, (unsigned long)raw->node_id);
	if (!dev)
		return LIBUSB_ERROR_NO_MEM;
	dpriv = usbi_get_device_priv(dev);
	memset(dpriv, 0, sizeof(*dpriv));
	memcpy(dpriv->location, raw->location, sizeof(dpriv->location));
	dpriv->location[sizeof(dpriv->location) - 1] = 0;
	dpriv->configuration_value = raw->configuration_value;
	dpriv->interface_count = raw->interface_count;
	for (index = 0; index < raw->interface_count && index < FPOS_USB_RAW_MAXIMUM_INTERFACES; index++)
		dpriv->interface_numbers[index] = raw->interfaces[index].number;
	error = read_descriptors(dpriv->location, descriptor, &dpriv->configuration, &dpriv->configuration_length);
	if (error == LIBUSB_SUCCESS) {
		/* Only the active configuration is known. */
		descriptor[17] = 1;
		memcpy(&dev->device_descriptor, descriptor, LIBUSB_DT_DEVICE_SIZE);
		usbi_localize_device_descriptor(&dev->device_descriptor);
		place_of(dpriv->location, &dev->bus_number, &dev->port_number);
		dev->device_address = (uint8_t)(raw->node_id & 0x7F);
		dev->speed = libusb_speed_of(raw->speed);
		error = usbi_sanitize_device(dev);
	}
	if (error != LIBUSB_SUCCESS) {
		libusb_unref_device(dev);
		return error;
	}
	usbi_connect_device(dev);
	return LIBUSB_SUCCESS;
}

/* Brings Ctx's devices in line with the list. */
static void reconcile(struct libusb_context *ctx, const struct fpos_usb_raw_list *list)
{
	struct libusb_device *dev, *gone[FPOS_USB_RAW_MAXIMUM_DEVICES * 2];
	unsigned int index, count = 0;
	int found;

	for (index = 0; index < list->count && index < FPOS_USB_RAW_MAXIMUM_DEVICES; index++) {
		dev = usbi_get_device_by_session_id(ctx, (unsigned long)list->devices[index].node_id);
		if (dev)
			libusb_unref_device(dev);
		else
			add_device(ctx, &list->devices[index]);
	}
	usbi_mutex_lock(&ctx->usb_devs_lock);
	for_each_device(ctx, dev) {
		found = 0;
		for (index = 0; index < list->count && index < FPOS_USB_RAW_MAXIMUM_DEVICES; index++)
			if (dev->session_data == (unsigned long)list->devices[index].node_id)
				found = 1;
		if (!found && count < ARRAYSIZE(gone))
			gone[count++] = libusb_ref_device(dev);
	}
	usbi_mutex_unlock(&ctx->usb_devs_lock);
	for (index = 0; index < count; index++) {
		usbi_disconnect_device(gone[index]);
		libusb_unref_device(gone[index]);
	}
}

static void scan_all_contexts(void)
{
	struct fpos_usb_raw_list *list = malloc(sizeof(*list));
	struct libusb_context *ctx;

	if (!list)
		return;
	if (read_list(list) == LIBUSB_SUCCESS) {
		usbi_mutex_static_lock(&active_contexts_lock);
		for_each_context(ctx)
			reconcile(ctx, list);
		usbi_mutex_static_unlock(&active_contexts_lock);
	}
	free(list);
}

static void *hotplug_main(void *argument)
{
	UNUSED(argument);
	while (!hotplug_stop) {
		usleep(BACKEND_HOTPLUG_MILLISECONDS * 1000);
		if (!hotplug_stop)
			scan_all_contexts();
	}
	return NULL;
}

/* --- The back end --------------------------------------------------------- */

static int backend_init(struct libusb_context *ctx)
{
	struct fpos_usb_raw_list *list = malloc(sizeof(*list));
	int error;

	if (!list)
		return LIBUSB_ERROR_NO_MEM;
	error = read_list(list);
	if (error == LIBUSB_SUCCESS)
		reconcile(ctx, list);
	free(list);
	if (error != LIBUSB_SUCCESS)
		return error;
	pthread_mutex_lock(&hotplug_lock);
	if (context_count++ == 0) {
		hotplug_stop = 0;
		hotplug_running = pthread_create(&hotplug_thread, NULL, hotplug_main, NULL) == 0;
	}
	pthread_mutex_unlock(&hotplug_lock);
	return LIBUSB_SUCCESS;
}

static void backend_exit(struct libusb_context *ctx)
{
	UNUSED(ctx);
	pthread_mutex_lock(&hotplug_lock);
	if (--context_count == 0 && hotplug_running) {
		hotplug_stop = 1;
		pthread_join(hotplug_thread, NULL);
		hotplug_running = 0;
	}
	pthread_mutex_unlock(&hotplug_lock);
}

static void backend_hotplug_poll(void)
{
	scan_all_contexts();
}

static int backend_open(struct libusb_device_handle *handle)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	struct device_priv *dpriv = usbi_get_device_priv(handle->dev);
	struct grant *grant;
	int error = LIBUSB_ERROR_ACCESS, index;

	memset(hpriv, 0, sizeof(*hpriv));
	pthread_mutex_init(&hpriv->lock, NULL);
	/* One interface for control transfers: the first that opens. */
	for (index = 0; index < dpriv->interface_count; index++) {
		error = open_grant(handle, dpriv->interface_numbers[index], &grant);
		if (error == LIBUSB_SUCCESS)
			break;
	}
	if (error != LIBUSB_SUCCESS) {
		pthread_mutex_destroy(&hpriv->lock);
		return error;
	}
	if (pthread_create(&hpriv->thread, NULL, completion_thread, hpriv) != 0) {
		close_grant(grant);
		pthread_mutex_destroy(&hpriv->lock);
		return LIBUSB_ERROR_NO_MEM;
	}
	hpriv->thread_running = 1;
	return LIBUSB_SUCCESS;
}

static void backend_close(struct libusb_device_handle *handle)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	int index;

	hpriv->stop = 1;
	if (hpriv->thread_running)
		pthread_join(hpriv->thread, NULL);
	for (index = 0; index < BACKEND_MAX_GRANTS; index++)
		close_grant(&hpriv->grants[index]);
	pthread_mutex_destroy(&hpriv->lock);
}

static int backend_get_active_config_descriptor(struct libusb_device *dev, void *buffer, size_t length)
{
	struct device_priv *dpriv = usbi_get_device_priv(dev);

	if (!dpriv->configuration || dpriv->configuration_length < LIBUSB_DT_CONFIG_SIZE)
		return LIBUSB_ERROR_NOT_FOUND;
	if (length > dpriv->configuration_length)
		length = dpriv->configuration_length;
	memcpy(buffer, dpriv->configuration, length);
	return (int)length;
}

static int backend_get_config_descriptor(struct libusb_device *dev, uint8_t index, void *buffer, size_t length)
{
	if (index != 0)
		return LIBUSB_ERROR_NOT_FOUND;
	return backend_get_active_config_descriptor(dev, buffer, length);
}

static int backend_get_configuration(struct libusb_device_handle *handle, uint8_t *config)
{
	*config = ((struct device_priv *)usbi_get_device_priv(handle->dev))->configuration_value;
	return LIBUSB_SUCCESS;
}

static int backend_set_configuration(struct libusb_device_handle *handle, int config)
{
	struct device_priv *dpriv = usbi_get_device_priv(handle->dev);

	/* The kernel configures the device; choosing another is not a
	   program's. */
	return config == dpriv->configuration_value ? LIBUSB_SUCCESS : LIBUSB_ERROR_NOT_SUPPORTED;
}

static int backend_claim_interface(struct libusb_device_handle *handle, uint8_t number)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	struct grant *grant;
	int error;

	pthread_mutex_lock(&hpriv->lock);
	error = open_grant(handle, number, &grant);
	if (error == LIBUSB_SUCCESS)
		grant->claimed = 1;
	pthread_mutex_unlock(&hpriv->lock);
	return error;
}

static int backend_release_interface(struct libusb_device_handle *handle, uint8_t number)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	struct grant *grant;
	int index, busy = 0;

	pthread_mutex_lock(&hpriv->lock);
	grant = find_grant(hpriv, number);
	if (grant) {
		grant->claimed = 0;
		for (index = 0; index < FPOS_DRIVER_RING_ENTRIES; index++)
			if (grant->outstanding[index].in_use)
				busy = 1;
	}
	pthread_mutex_unlock(&hpriv->lock);
	if (!grant)
		return LIBUSB_ERROR_NOT_FOUND;
	/* The grant stays open for control transfers until the handle closes. */
	return busy ? LIBUSB_ERROR_BUSY : LIBUSB_SUCCESS;
}

/* Waits for one entry the back end itself put on the ring (no transfer:
   setting an alternate setting, clearing a halt). Lock held. */
static int run_operation(struct handle_priv *hpriv, struct grant *grant, uint16_t operation, uint64_t code)
{
	struct fpos_driver_ring_entry entry, completion;
	int64_t events[1];
	int attempts;

	memset(&entry, 0, sizeof(entry));
	entry.request_id = ++hpriv->next_id;
	entry.operation = operation;
	entry.code = code;
	if (!put_entry(&grant->submission, &entry))
		return LIBUSB_ERROR_BUSY;
	if (consumer_wants_signal(&grant->submission))
		fpos_syscall1(FPOS_CALL_SET_EVENT, (long)grant->submit_event);
	/* The completion thread takes the others meanwhile only once the
	   lock is let go: entries before ours are handled here. */
	for (attempts = 0; attempts < 100; attempts++) {
		while (take_entry(&grant->completion, &completion) == 1) {
			if (completion.request_id == entry.request_id)
				return completion.status == FPOS_ERROR_NONE ? LIBUSB_SUCCESS : libusb_error_of(-completion.status);
			take_completion(hpriv, grant, &completion);
		}
		events[0] = grant->complete_event;
		if (prepare_to_sleep(&grant->completion))
			fpos_syscall4(FPOS_CALL_WAIT_FOR_HANDLES, (long)events, 1, 50, 0);
		*grant->completion.consumer_sleeping = 0;
	}
	return LIBUSB_ERROR_TIMEOUT;
}

static int backend_set_interface_altsetting(struct libusb_device_handle *handle, uint8_t number, uint8_t setting)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	struct grant *grant;
	/* The interface (bits 0-7) and the setting (bits 8-15). */
	uint64_t code = (uint64_t)number | ((uint64_t)setting << 8);
	int error;

	pthread_mutex_lock(&hpriv->lock);
	grant = find_grant(hpriv, number);
	error = grant ? run_operation(hpriv, grant, FPOS_DRIVER_USB_SET_INTERFACE, code) : LIBUSB_ERROR_NOT_FOUND;
	pthread_mutex_unlock(&hpriv->lock);
	return error;
}

static int backend_clear_halt(struct libusb_device_handle *handle, unsigned char endpoint)
{
	struct handle_priv *hpriv = usbi_get_device_handle_priv(handle);
	struct grant *grant = NULL;
	int index, error;

	pthread_mutex_lock(&hpriv->lock);
	for (index = 0; index < BACKEND_MAX_GRANTS; index++)
		if (hpriv->grants[index].in_use && grant_has_endpoint(&hpriv->grants[index], endpoint))
			grant = &hpriv->grants[index];
	error = grant ? run_operation(hpriv, grant, FPOS_DRIVER_USB_CLEAR_HALT, endpoint) : LIBUSB_ERROR_NOT_FOUND;
	pthread_mutex_unlock(&hpriv->lock);
	return error;
}

static int backend_kernel_driver_active(struct libusb_device_handle *handle, uint8_t number)
{
	struct fpos_usb_raw_list *list = malloc(sizeof(*list));
	struct device_priv *dpriv = usbi_get_device_priv(handle->dev);
	unsigned int index, item;
	int result = LIBUSB_ERROR_NOT_FOUND;

	if (!list)
		return LIBUSB_ERROR_NO_MEM;
	if (read_list(list) == LIBUSB_SUCCESS)
		for (index = 0; index < list->count && index < FPOS_USB_RAW_MAXIMUM_DEVICES; index++)
			if (strncmp(list->devices[index].location, dpriv->location, sizeof(dpriv->location)) == 0)
				for (item = 0; item < list->devices[index].interface_count; item++)
					if (list->devices[index].interfaces[item].number == number) {
						uint8_t bound = list->devices[index].interfaces[item].bound;

						result = bound == FPOS_USB_RAW_KERNEL_DRIVER || bound == FPOS_USB_RAW_USER_MODE_DRIVER;
					}
	free(list);
	return result;
}

static void backend_destroy_device(struct libusb_device *dev)
{
	struct device_priv *dpriv = usbi_get_device_priv(dev);

	free(dpriv->configuration);
	dpriv->configuration = NULL;
}

static int backend_submit_transfer(struct usbi_transfer *itransfer)
{
	struct libusb_transfer *transfer = USBI_TRANSFER_TO_LIBUSB_TRANSFER(itransfer);
	struct handle_priv *hpriv = usbi_get_device_handle_priv(transfer->dev_handle);
	struct transfer_priv *tpriv = usbi_get_transfer_priv(itransfer);
	struct grant *grant = NULL;
	int index, error;

	memset(tpriv, 0, sizeof(*tpriv));
	pthread_mutex_lock(&hpriv->lock);
	switch (transfer->type) {
	case LIBUSB_TRANSFER_TYPE_CONTROL: {
		struct libusb_control_setup *setup = (struct libusb_control_setup *)transfer->buffer;

		/* A request to an interface goes on that interface's grant. */
		if ((setup->bmRequestType & 0x1F) == LIBUSB_RECIPIENT_INTERFACE)
			grant = find_grant(hpriv, (uint8_t)(libusb_le16_to_cpu(setup->wIndex) & 0xFF));
		else if ((setup->bmRequestType & 0x1F) == LIBUSB_RECIPIENT_ENDPOINT)
			for (index = 0; index < BACKEND_MAX_GRANTS; index++)
				if (hpriv->grants[index].in_use &&
				    grant_has_endpoint(&hpriv->grants[index], (unsigned char)libusb_le16_to_cpu(setup->wIndex)))
					grant = &hpriv->grants[index];
		for (index = 0; !grant && index < BACKEND_MAX_GRANTS; index++)
			if (hpriv->grants[index].in_use)
				grant = &hpriv->grants[index];
		break;
	}
	case LIBUSB_TRANSFER_TYPE_BULK:
	case LIBUSB_TRANSFER_TYPE_INTERRUPT:
		for (index = 0; index < BACKEND_MAX_GRANTS; index++)
			if (hpriv->grants[index].in_use && grant_has_endpoint(&hpriv->grants[index], transfer->endpoint))
				grant = &hpriv->grants[index];
		break;
	default:
		pthread_mutex_unlock(&hpriv->lock);
		return LIBUSB_ERROR_NOT_SUPPORTED;
	}
	if (!grant) {
		pthread_mutex_unlock(&hpriv->lock);
		return LIBUSB_ERROR_NOT_FOUND;
	}
	tpriv->grant = grant;
	if (transfer->type != LIBUSB_TRANSFER_TYPE_CONTROL)
		tpriv->max_packet = grant_endpoint(grant, transfer->endpoint)->maximum_packet & 0x7FF;
	error = submit_piece(hpriv, itransfer);
	pthread_mutex_unlock(&hpriv->lock);
	return error;
}

static int backend_cancel_transfer(struct usbi_transfer *itransfer)
{
	struct libusb_transfer *transfer = USBI_TRANSFER_TO_LIBUSB_TRANSFER(itransfer);
	struct handle_priv *hpriv = usbi_get_device_handle_priv(transfer->dev_handle);
	struct transfer_priv *tpriv = usbi_get_transfer_priv(itransfer);
	struct fpos_driver_ring_entry entry;
	int error = LIBUSB_ERROR_NOT_FOUND;

	pthread_mutex_lock(&hpriv->lock);
	if (tpriv->grant && tpriv->request_id) {
		tpriv->cancelled = 1;
		memset(&entry, 0, sizeof(entry));
		entry.request_id = tpriv->request_id;
		entry.operation = FPOS_DRIVER_REQUEST_CANCEL;
		if (put_entry(&tpriv->grant->submission, &entry)) {
			if (consumer_wants_signal(&tpriv->grant->submission))
				fpos_syscall1(FPOS_CALL_SET_EVENT, (long)tpriv->grant->submit_event);
			error = LIBUSB_SUCCESS;
		} else {
			error = LIBUSB_ERROR_BUSY;
		}
	}
	pthread_mutex_unlock(&hpriv->lock);
	return error;
}

static void backend_clear_transfer_priv(struct usbi_transfer *itransfer)
{
	struct transfer_priv *tpriv = usbi_get_transfer_priv(itransfer);

	tpriv->request_id = 0;
}

static int backend_handle_transfer_completion(struct usbi_transfer *itransfer)
{
	struct transfer_priv *tpriv = usbi_get_transfer_priv(itransfer);
	int status = status_of(tpriv->status);

	if (tpriv->cancelled && (status == LIBUSB_TRANSFER_CANCELLED || status == LIBUSB_TRANSFER_COMPLETED))
		return usbi_handle_transfer_cancellation(itransfer);
	return usbi_handle_transfer_completion(itransfer, (enum libusb_transfer_status)status);
}

const struct usbi_os_backend usbi_backend = {
	.name = "FreePascalOS /dev/usb",
	/* No get_device_list: hotplug (the devices are the context's list). */
	.caps = 0,
	.init = backend_init,
	.exit = backend_exit,
	.hotplug_poll = backend_hotplug_poll,
	.open = backend_open,
	.close = backend_close,
	.get_active_config_descriptor = backend_get_active_config_descriptor,
	.get_config_descriptor = backend_get_config_descriptor,
	.get_configuration = backend_get_configuration,
	.set_configuration = backend_set_configuration,
	.claim_interface = backend_claim_interface,
	.release_interface = backend_release_interface,
	.set_interface_altsetting = backend_set_interface_altsetting,
	.clear_halt = backend_clear_halt,
	.kernel_driver_active = backend_kernel_driver_active,
	.destroy_device = backend_destroy_device,
	.submit_transfer = backend_submit_transfer,
	.cancel_transfer = backend_cancel_transfer,
	.clear_transfer_priv = backend_clear_transfer_priv,
	.handle_transfer_completion = backend_handle_transfer_completion,
	.device_priv_size = sizeof(struct device_priv),
	.device_handle_priv_size = sizeof(struct handle_priv),
	.transfer_priv_size = sizeof(struct transfer_priv),
};
