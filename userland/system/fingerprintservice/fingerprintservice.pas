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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  The fingerprint service (docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): the readers' drivers
  register with it; it enrols and verifies users' fingers on them and
  keeps who enrolled which template in /etc/fingerprints. Clients: the
  fingerprint command, login (Fingerprint.Client).
}
program fingerprintservice;

{$mode objfpc}{$H+}

uses
  SysUtils,
  FingerprintService.Server;

var
  Server: TFingerprintServer;

begin
  Server := TFingerprintServer.Create;
  if not Server.OpenPort then
  begin
    WriteLn(StdErr, 'fingerprintservice: the port "fingerprint" cannot be made (another fingerprint service?)');
    Halt(1);
  end;
  WriteLn('fingerprintservice: ready');
  Server.Run;
end.
