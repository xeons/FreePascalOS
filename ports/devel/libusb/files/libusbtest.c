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

/*
 * libusbtest: libusb over /dev/usb (the port's freepascalos back end).
 *
 *   libusbtest list              every device: ids, place, speed,
 *                                configuration and interfaces
 *   libusbtest control VID:PID   opens the device; GET_STATUS, the
 *                                device descriptor and the product
 *                                string by control transfers
 *   libusbtest mtp VID:PID       claims an MTP interface (class 06) and
 *                                asks GetDeviceInfo by bulk transfers:
 *                                the command, the data, the response
 *   libusbtest hotplug VID:PID SECONDS
 *                                prints "arrived" and "left" as the
 *                                device comes and goes
 *
 * Each prints "libusbtest: ok" at the end when everything worked.
 */

#include <libusb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int parse_ids(const char *text, uint16_t *vendor, uint16_t *product)
{
	unsigned int v, p;

	if (sscanf(text, "%x:%x", &v, &p) != 2)
		return 0;
	*vendor = (uint16_t)v;
	*product = (uint16_t)p;
	return 1;
}

static int list_devices(libusb_context *context)
{
	libusb_device **devices;
	ssize_t count, index;
	int item;

	count = libusb_get_device_list(context, &devices);
	if (count < 0) {
		printf("libusbtest: list: %s\n", libusb_error_name((int)count));
		return 1;
	}
	for (index = 0; index < count; index++) {
		struct libusb_device_descriptor descriptor;
		struct libusb_config_descriptor *configuration;
		libusb_device *device = devices[index];

		if (libusb_get_device_descriptor(device, &descriptor) != 0)
			continue;
		printf("device %04x:%04x bus %u port %u speed %d class %02x usb %x.%02x\n", descriptor.idVendor,
			descriptor.idProduct, libusb_get_bus_number(device), libusb_get_port_number(device),
			libusb_get_device_speed(device), descriptor.bDeviceClass, descriptor.bcdUSB >> 8,
			descriptor.bcdUSB & 0xFF);
		if (libusb_get_active_config_descriptor(device, &configuration) != 0) {
			printf("  no configuration descriptor\n");
			continue;
		}
		printf("  configuration %u, %u interfaces, total %u bytes\n", configuration->bConfigurationValue,
			configuration->bNumInterfaces, configuration->wTotalLength);
		for (item = 0; item < configuration->bNumInterfaces; item++) {
			const struct libusb_interface_descriptor *setting = &configuration->interface[item].altsetting[0];
			int endpoint;

			printf("  interface %u class %02x/%02x/%02x, %u endpoints:", setting->bInterfaceNumber,
				setting->bInterfaceClass, setting->bInterfaceSubClass, setting->bInterfaceProtocol,
				setting->bNumEndpoints);
			for (endpoint = 0; endpoint < setting->bNumEndpoints; endpoint++)
				printf(" %02x", setting->endpoint[endpoint].bEndpointAddress);
			printf("\n");
		}
		libusb_free_config_descriptor(configuration);
	}
	printf("libusbtest: %d devices\n", (int)count);
	libusb_free_device_list(devices, 1);
	printf("libusbtest: ok\n");
	return 0;
}

static libusb_device_handle *open_ids(libusb_context *context, const char *ids)
{
	uint16_t vendor, product;
	libusb_device_handle *handle;

	if (!parse_ids(ids, &vendor, &product)) {
		printf("libusbtest: not VID:PID: %s\n", ids);
		return NULL;
	}
	handle = libusb_open_device_with_vid_pid(context, vendor, product);
	if (!handle)
		printf("libusbtest: cannot open %04x:%04x\n", vendor, product);
	return handle;
}

static int control_transfers(libusb_context *context, const char *ids)
{
	libusb_device_handle *handle = open_ids(context, ids);
	unsigned char data[256];
	struct libusb_device_descriptor descriptor;
	int length, failed = 0;

	if (!handle)
		return 1;
	length = libusb_control_transfer(handle, LIBUSB_ENDPOINT_IN | LIBUSB_REQUEST_TYPE_STANDARD |
		LIBUSB_RECIPIENT_DEVICE, LIBUSB_REQUEST_GET_STATUS, 0, 0, data, 2, 1000);
	if (length == 2)
		printf("status %02x%02x\n", data[1], data[0]);
	else {
		printf("libusbtest: GET_STATUS: %s\n", libusb_error_name(length));
		failed = 1;
	}
	length = libusb_get_descriptor(handle, LIBUSB_DT_DEVICE, 0, data, LIBUSB_DT_DEVICE_SIZE);
	libusb_get_device_descriptor(libusb_get_device(handle), &descriptor);
	if (length == LIBUSB_DT_DEVICE_SIZE && data[1] == LIBUSB_DT_DEVICE &&
	    (data[8] | (data[9] << 8)) == descriptor.idVendor)
		printf("device descriptor read, vendor %02x%02x\n", data[9], data[8]);
	else {
		printf("libusbtest: GET_DESCRIPTOR: %s\n", length < 0 ? libusb_error_name(length) : "wrong bytes");
		failed = 1;
	}
	if (descriptor.iProduct) {
		length = libusb_get_string_descriptor_ascii(handle, descriptor.iProduct, data, sizeof(data));
		if (length > 0)
			printf("product \"%s\"\n", data);
		else {
			printf("libusbtest: product string: %s\n", libusb_error_name(length));
			failed = 1;
		}
	}
	libusb_close(handle);
	if (!failed)
		printf("libusbtest: ok\n");
	return failed;
}

static void put32(unsigned char *at, uint32_t value)
{
	at[0] = (unsigned char)value;
	at[1] = (unsigned char)(value >> 8);
	at[2] = (unsigned char)(value >> 16);
	at[3] = (unsigned char)(value >> 24);
}

static uint32_t get32(const unsigned char *at)
{
	return (uint32_t)at[0] | ((uint32_t)at[1] << 8) | ((uint32_t)at[2] << 16) | ((uint32_t)at[3] << 24);
}

/* An MTP container's type and code. */
static void describe_container(const char *what, const unsigned char *data, int length)
{
	if (length < 12)
		printf("%s: %d bytes\n", what, length);
	else
		printf("%s: %d bytes, length %u type %u code %04x\n", what, length, get32(data), data[4] | (data[5] << 8),
			data[6] | (data[7] << 8));
}

static int mtp_device_info(libusb_context *context, const char *ids)
{
	libusb_device_handle *handle = open_ids(context, ids);
	struct libusb_config_descriptor *configuration;
	unsigned char command[12], *data;
	unsigned char bulk_in = 0, bulk_out = 0;
	int interface_number = -1, item, endpoint, error, moved, failed = 1;
	int data_length = 0, response_length = 0;
	unsigned char response[64];

	if (!handle)
		return 1;
	if (libusb_get_active_config_descriptor(libusb_get_device(handle), &configuration) == 0) {
		for (item = 0; item < configuration->bNumInterfaces; item++) {
			const struct libusb_interface_descriptor *setting = &configuration->interface[item].altsetting[0];

			if (setting->bInterfaceClass != LIBUSB_CLASS_IMAGE)
				continue;
			interface_number = setting->bInterfaceNumber;
			for (endpoint = 0; endpoint < setting->bNumEndpoints; endpoint++) {
				const struct libusb_endpoint_descriptor *found = &setting->endpoint[endpoint];

				if ((found->bmAttributes & 3) != LIBUSB_TRANSFER_TYPE_BULK)
					continue;
				if (found->bEndpointAddress & LIBUSB_ENDPOINT_IN)
					bulk_in = found->bEndpointAddress;
				else
					bulk_out = found->bEndpointAddress;
			}
		}
		libusb_free_config_descriptor(configuration);
	}
	if (interface_number < 0 || !bulk_in || !bulk_out) {
		printf("libusbtest: no MTP interface with bulk endpoints\n");
		libusb_close(handle);
		return 1;
	}
	error = libusb_claim_interface(handle, interface_number);
	if (error != 0) {
		printf("libusbtest: claim interface %d: %s\n", interface_number, libusb_error_name(error));
		libusb_close(handle);
		return 1;
	}
	printf("claimed interface %d (bulk %02x and %02x)\n", interface_number, bulk_out, bulk_in);
	/* GetDeviceInfo (1001h), transaction 1: a command container. */
	put32(command, sizeof(command));
	command[4] = 1;
	command[5] = 0;
	command[6] = 0x01;
	command[7] = 0x10;
	put32(command + 8, 1);
	data = malloc(16384);
	error = libusb_bulk_transfer(handle, bulk_out, command, sizeof(command), &moved, 2000);
	if (error != 0 || moved != (int)sizeof(command)) {
		printf("libusbtest: command: %s, %d bytes\n", libusb_error_name(error), moved);
		goto out;
	}
	printf("command sent\n");
	/* The data container (longer than one 4 KiB piece is fine), then
	   the response; QEMU may put both in one read. */
	error = libusb_bulk_transfer(handle, bulk_in, data, 16384, &data_length, 2000);
	if (error != 0 || data_length < 12) {
		printf("libusbtest: data: %s, %d bytes\n", libusb_error_name(error), data_length);
		goto out;
	}
	describe_container("data", data, data_length);
	if (data_length >= 12 && (data[4] | (data[5] << 8)) == 2) {
		error = libusb_bulk_transfer(handle, bulk_in, response, sizeof(response), &response_length, 2000);
		if (error != 0) {
			printf("libusbtest: response: %s\n", libusb_error_name(error));
			goto out;
		}
		describe_container("response", response, response_length);
	} else {
		memcpy(response, data, data_length < (int)sizeof(response) ? (size_t)data_length : sizeof(response));
		response_length = data_length;
	}
	if (response_length >= 12 && (response[4] | (response[5] << 8)) == 3 &&
	    (response[6] | (response[7] << 8)) == 0x2001) {
		printf("response OK\n");
		failed = 0;
	}
out:
	free(data);
	error = libusb_release_interface(handle, interface_number);
	if (error != 0 && error != LIBUSB_ERROR_BUSY) {
		printf("libusbtest: release: %s\n", libusb_error_name(error));
		failed = 1;
	}
	libusb_close(handle);
	if (!failed)
		printf("libusbtest: ok\n");
	return failed;
}

static uint16_t watched_vendor, watched_product;
static int arrived, left;

static int LIBUSB_CALL hotplug_event(libusb_context *context, libusb_device *device, libusb_hotplug_event event,
	void *data)
{
	(void)context;
	(void)device;
	(void)data;
	if (event == LIBUSB_HOTPLUG_EVENT_DEVICE_ARRIVED) {
		arrived++;
		printf("arrived %04x:%04x\n", watched_vendor, watched_product);
	} else {
		left++;
		printf("left %04x:%04x\n", watched_vendor, watched_product);
	}
	fflush(stdout);
	return 0;
}

static int watch_hotplug(libusb_context *context, const char *ids, int seconds)
{
	libusb_hotplug_callback_handle callback;
	struct timeval wait = { 0, 200000 };
	time_t end;
	int error;

	if (!libusb_has_capability(LIBUSB_CAP_HAS_HOTPLUG)) {
		printf("libusbtest: no hotplug\n");
		return 1;
	}
	if (!parse_ids(ids, &watched_vendor, &watched_product)) {
		printf("libusbtest: not VID:PID: %s\n", ids);
		return 1;
	}
	error = libusb_hotplug_register_callback(context, LIBUSB_HOTPLUG_EVENT_DEVICE_ARRIVED |
		LIBUSB_HOTPLUG_EVENT_DEVICE_LEFT, 0, watched_vendor, watched_product, LIBUSB_HOTPLUG_MATCH_ANY,
		hotplug_event, NULL, &callback);
	if (error != 0) {
		printf("libusbtest: register: %s\n", libusb_error_name(error));
		return 1;
	}
	printf("watching %04x:%04x\n", watched_vendor, watched_product);
	fflush(stdout);
	end = time(NULL) + seconds;
	while (time(NULL) < end && !(arrived && left))
		libusb_handle_events_timeout_completed(context, &wait, NULL);
	libusb_hotplug_deregister_callback(context, callback);
	printf("libusbtest: %d arrived, %d left\n", arrived, left);
	if (arrived && left)
		printf("libusbtest: ok\n");
	return !(arrived && left);
}

int main(int argc, char **argv)
{
	libusb_context *context;
	int error, result = 2;

	error = libusb_init_context(&context, NULL, 0);
	if (error != 0) {
		printf("libusbtest: init: %s\n", libusb_error_name(error));
		return 1;
	}
	if (argc == 2 && strcmp(argv[1], "list") == 0)
		result = list_devices(context);
	else if (argc == 3 && strcmp(argv[1], "control") == 0)
		result = control_transfers(context, argv[2]);
	else if (argc == 3 && strcmp(argv[1], "mtp") == 0)
		result = mtp_device_info(context, argv[2]);
	else if (argc == 4 && strcmp(argv[1], "hotplug") == 0)
		result = watch_hotplug(context, argv[2], atoi(argv[3]));
	else
		fprintf(stderr, "usage: libusbtest list | control VID:PID | mtp VID:PID | hotplug VID:PID SECONDS\n");
	libusb_exit(context);
	return result;
}
