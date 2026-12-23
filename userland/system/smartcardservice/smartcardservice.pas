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
  The smart card service (docs/architecture/
  driver-framework-user-mode-u3.md, "Smart cards"): CCID readers
  registered by usb-ccid, shared among programs with a PC/SC-like API
  (Smartcard.Client). Clients: the smartcard command.
}
program smartcardservice;

{$mode objfpc}{$H+}

uses
  SysUtils,
  SmartcardService.Server;

var
  Server: TSmartcardServer;

begin
  Server := TSmartcardServer.Create;
  if not Server.OpenPort then
  begin
    WriteLn(StdErr, 'smartcardservice: the port "smartcard" cannot be made (another smart card service?)');
    Halt(1);
  end;
  WriteLn('smartcardservice: ready');
  Server.Run;
end.
