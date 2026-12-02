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

// Device control requests: an ioctl the C library does not answer itself
// goes to the device behind the descriptor (device-control.cpp).

#pragma once

namespace fpos {

// Sends request to the device fd names: with its argument record (the
// size and direction Linux's encoding of the request carries) through
// CallControlHandleWithData, or with arg itself through
// CallControlHandle when the request carries no size. Returns 0 or an
// errno (ENOTTY for a descriptor that takes no such request); *result
// is the request's result.
int control_device(int fd, unsigned long request, void *arg, int *result);

} // namespace fpos
