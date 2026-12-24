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
  The print service (docs/architecture/driver-framework-user-mode-u3.md,
  "Printing"): printers on the network (IPP, added by URI) and on USB
  (IPP over USB or legacy, from the usb-printer driver), a spooled
  queue of jobs, IPP Everywhere for the document formats, and HTTP
  exchanges with a printer for its scanner (eSCL). Clients: print,
  scan, the print dialog.
}
program printservice;

{$mode objfpc}{$H+}

uses
  SysUtils,
  PrintService.Printers,
  PrintService.Server,
  PrintService.UsbPrinters;

var
  Server: TPrintServer;
  Asked: Integer;

begin
  LoadPrinterList;
  Server := TPrintServer.Create;
  if not Server.OpenPort then
  begin
    WriteLn(StdErr, 'printservice: the port "print" cannot be made (another print service?)');
    Halt(1);
  end;
  Server.StartWorkers;
  { The USB printers plugged in before this service started. }
  Asked := AskUsbPrintersAgain;
  if Asked > 0 then
    WriteLn('printservice: asked ', Asked, ' USB printer driver(s) to register again');
  WriteLn('printservice: ready');
  Server.Run;
end.
