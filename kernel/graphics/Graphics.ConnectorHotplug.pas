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
  Out-of-band hotplug of a display connector (Linux 7.3.7's
  drm_connector_oob_hotplug_event, drivers/gpu/drm/drm_connector.c):
  something other than the GPU's own HPD line (a USB Type-C port's
  DisplayPort alternate mode) says a connector's sink came or went.
  The connector is found by its firmware node (connector->fwnode): a
  GPU driver registers each connector whose node it knows (i915's
  intel_acpi_assign_connector_fwnodes), and a report for a node no
  connector has goes nowhere, as on Linux. The handler runs on the
  reporter's thread at passive level (Linux calls oob_hotplug_event
  from the Type-C driver's work too).
}
unit Graphics.ConnectorHotplug;

{$mode objfpc}

interface

type
  TConnectorHotplugHandler = procedure(Context: Pointer; Connected: Boolean);

{ Context's connector is the one with FirmwareNode; False if full. }
function RegisterConnectorHotplug(FirmwareNode: Pointer; Handler: TConnectorHotplugHandler; Context: Pointer): Boolean;
procedure UnregisterConnectorHotplug(Context: Pointer);
{ drm_connector_oob_hotplug_event. }
procedure ReportConnectorHotplug(FirmwareNode: Pointer; Connected: Boolean);
{ How many reports found no connector (for the diagnostics). }
function UnmatchedConnectorHotplugs: LongWord;

implementation

uses
  Runtime.Memory,
  Kernel.Mutex;

const
  MaximumConnectors = 16;

type
  TEntry = record
    FirmwareNode: Pointer;
    Handler: TConnectorHotplugHandler;
    Context: Pointer;
  end;

var
  Lock: TMutex;
  Ready: Boolean;
  Entries: array[0..MaximumConnectors - 1] of TEntry;
  Unmatched: LongWord;

procedure EnsureReady;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  Ready := True;
end;

function RegisterConnectorHotplug(FirmwareNode: Pointer; Handler: TConnectorHotplugHandler; Context: Pointer): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if FirmwareNode = nil then
    Exit;
  EnsureReady;
  AcquireMutex(Lock);
  for Index := 0 to MaximumConnectors - 1 do
    if Entries[Index].FirmwareNode = nil then
    begin
      Entries[Index].FirmwareNode := FirmwareNode;
      Entries[Index].Handler := Handler;
      Entries[Index].Context := Context;
      Result := True;
      Break;
    end;
  ReleaseMutex(Lock);
end;

procedure UnregisterConnectorHotplug(Context: Pointer);
var
  Index: LongInt;
begin
  EnsureReady;
  AcquireMutex(Lock);
  for Index := 0 to MaximumConnectors - 1 do
    if Entries[Index].Context = Context then
      ZeroMemory(@Entries[Index], SizeOf(Entries[Index]));
  ReleaseMutex(Lock);
end;

procedure ReportConnectorHotplug(FirmwareNode: Pointer; Connected: Boolean);
var
  Index: LongInt;
  Found: TEntry;
begin
  if FirmwareNode = nil then
  begin
    Inc(Unmatched);
    Exit;
  end;
  EnsureReady;
  ZeroMemory(@Found, SizeOf(Found));
  AcquireMutex(Lock);
  for Index := 0 to MaximumConnectors - 1 do
    if Entries[Index].FirmwareNode = FirmwareNode then
    begin
      Found := Entries[Index];
      Break;
    end;
  ReleaseMutex(Lock);
  { The handler runs without the lock: it may talk to the sink. }
  if Assigned(Found.Handler) then
    Found.Handler(Found.Context, Connected)
  else
    Inc(Unmatched);
end;

function UnmatchedConnectorHotplugs: LongWord;
begin
  Result := Unmatched;
end;

end.
