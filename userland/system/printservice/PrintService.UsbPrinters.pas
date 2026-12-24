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
  USB printers across the print service's own restart: a usb-printer
  host's channel to the service is made by the driver service when the
  host starts ([service] port "print"), so a print service started
  again (or after the printer's driver, at boot) has no channel to the
  printers already plugged in. Once its port is open, the service has
  each running usb-printer relay restart its host (ControlRelayRestart:
  not counted against the restart limit, docs/architecture/
  driver-framework-user-mode-u3.md); the new host is given a channel to
  this service and registers its printer again.
}
unit PrintService.UsbPrinters;

{$mode objfpc}{$H+}

interface

{ The usb-printer relays asked to restart (-1: /dev/relays not read). }
function AskUsbPrintersAgain: Integer;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Objects;

const
  RelaysPath = '/dev/relays';
  PrinterDriverName = 'usb-printer';

function AskUsbPrintersAgain: Integer;
var
  Relays: Int64;
  List: ^TAbiRelayList;
  Command: TAbiRelayCommand;
  Index: Integer;
  Status: ^TAbiRelayStatus;
begin
  Result := -1;
  Relays := KernelOpen(RelaysPath, OpenRead);
  if Relays < 0 then
    Exit;
  New(List);
  try
    List^ := Default(TAbiRelayList);
    if KernelControlHandleWithData(Relays, ControlRelayList, List, SizeOf(List^), ControlDataOut) < 0 then
      Exit;
    Result := 0;
    for Index := 0 to LongInt(List^.Count) - 1 do
    begin
      if Index > High(List^.Relays) then
        Break;
      Status := @List^.Relays[Index];
      if (StrPas(@Status^.DriverName[0]) <> PrinterDriverName) or (Status^.State <> RelayStateRunning) then
        Continue;
      Command := Default(TAbiRelayCommand);
      Command.RelayId := Status^.RelayId;
      if KernelControlHandleWithData(Relays, ControlRelayRestart, @Command, SizeOf(Command), ControlDataIn) >= 0 then
        Inc(Result);
    end;
  finally
    Dispose(List);
    CloseHandle(Relays);
  end;
end;

end.
