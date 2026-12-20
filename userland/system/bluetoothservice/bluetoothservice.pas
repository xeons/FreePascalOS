{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  The Bluetooth service (/bin/bluetoothservice, started by the service
  manager): it holds /dev/bluetooth, keeps the paired devices' keys
  (/etc/bluetooth/devices, root only) and serves the port "bluetooth"
  the bluetooth command, the Control Panel and the taskbar ask
  (Sys.BluetoothService).
}
program bluetoothservice;

{$mode objfpc}
{$H+}

uses
  BluetoothService.Server;

begin
  RunBluetoothService;
end.
