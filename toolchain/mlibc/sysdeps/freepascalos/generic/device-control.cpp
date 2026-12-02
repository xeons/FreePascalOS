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

// Device control requests (ioctl) for the devices that take Linux's
// request numbers: the graphics nodes (docs/Graphics.md). The number
// says how big the argument record is and which way it goes, so the
// kernel copies the record in, the driver works on its copy, and the
// kernel copies it back.

#include "kernel.hpp"
#include "device-control.hpp"

#include <errno.h>
#include <sys/ioccom.h>

namespace fpos {

int control_device(int fd, unsigned long request, void *arg, int *result) {
	unsigned long size = _IOC_SIZE(request);
	unsigned long direction = _IOC_DIR(request);
	long r;
	if (size == 0) {
		r = call(FPOS_CALL_CONTROL_HANDLE, fd, request, arg);
	} else {
		long data_direction = 0;
		if (direction & _IOC_WRITE)
			data_direction |= FPOS_CONTROL_DATA_IN;
		if (direction & _IOC_READ)
			data_direction |= FPOS_CONTROL_DATA_OUT;
		r = call(FPOS_CALL_CONTROL_HANDLE_WITH_DATA, fd, request, arg, size, data_direction);
	}
	if (int e = error_of(r))
		return e == EOPNOTSUPP ? ENOTTY : e;
	*result = (int)r;
	return 0;
}

} // namespace fpos
