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
  The wireless service (/bin/wireless, started by the service manager):
  the supplicant of every Wi-Fi adapter - WPA2-Personal, WPA3-Personal
  (SAE), transition networks, Enhanced Open (OWE) and open networks -
  the stored networks (/etc/wireless/networks, root only) joined by
  themselves, and the port "wireless" the wifi command, the Control
  Panel and the taskbar ask (Sys.WirelessService). The addresses come
  from the network service as on any interface (DHCP on wlan0 once the
  link is up).
}
program wireless;

{$mode objfpc}
{$H+}

uses
  WirelessService.Server;

begin
  RunWirelessService;
end.
