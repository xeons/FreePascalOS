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
  The display layer's records (Drivers.DisplayDevice, Drivers.DisplayHolds):
  each display (/dev/display, /dev/display1...) as the layer keeps it,
  the driver's adapter it shows through, and the gate every call into
  that driver passes.

  A display is the layer's (the kernel's in the resource ledger): its
  device, number, modes, DPI and opener outlive its driver. The node
  that registered it (OwnerNode) holds its registration. While the
  driver stops (Drivers.DisplayHolds) the display is detached: no call
  reaches the adapter, the calls already in it are waited for (Linux's
  drm_dev_enter and drm_dev_exit around the driver's entry points, and
  drm_dev_unplug's synchronize_srcu), and the next driver of the same
  node that registers a display takes it back.
}
unit Drivers.DisplayRecords;

{$mode objfpc}

interface

uses
  Drivers.DisplayDevice,
  Drivers.DisplayModes;

const
  MaximumDisplays = 8;

  { TDisplay.State. }
  DisplayAttached = 0;
  { Its driver stops for a restart or a rebind: calls wait outside, the
    picture is kept for the next driver. }
  DisplayHeld = 1;
  { Its driver is gone (an unbind, or the start after a stop did not
    take it back): what needs a driver fails with ErrorNoDevice. }
  DisplayFailing = 2;

type
  PDisplay = ^TDisplay;
  TDisplay = record
    Number: LongInt;
    Adapter: TDisplayAdapter;
    Modes: TDisplayModeList;
    Dpi: LongWord;
    ScalePercent: LongWord;
    WidthMillimetres: LongWord;
    HeightMillimetres: LongWord;
    { The dpi kernel option at the boot mode's width (0: not given). }
    OptionDpi: LongWord;
    BootWidth: LongWord;
    { The mode when it was opened, given back on closing. }
    OpenedWidth: LongWord;
    OpenedHeight: LongWord;
    IsOpen: Boolean;
    Cursor: TDisplayCursor;
    { Moves the device was told of since the display was opened. }
    CursorMoves: QWord;
    { The ledger owner (device node) whose driver registered it; the
      kernel for the firmware's framebuffer. }
    OwnerNode: LongWord;
    { DisplayAttached, DisplayHeld, DisplayFailing. }
    State: PtrUInt;
    { Calls inside the adapter's routines now. }
    CallsInDriver: Int64;
    { Its driver went since the opener last mapped the framebuffer: the
      opener's mapping shows nothing (it was redirected), and the
      capabilities answer ErrorNoDevice until it maps it again. }
    MappingLost: Boolean;
    { The mode to set again when its driver comes back: the one it had
      when held (the one it was opened at, if it was closed since). }
    HeldWidth: LongWord;
    HeldHeight: LongWord;
    { How often its driver went, and came back. }
    Detachments: LongWord;
    Returns: LongWord;
    { The module of the driver that registered it (0: built in, or the
      firmware's), and its name kept once that module went (the
      adapter's routines, context and name were the module's). }
    DriverModule: LongInt;
    GoneDriverName: array[0..23] of Char;
  end;

var
  Displays: array[0..MaximumDisplays - 1] of PDisplay;
  RegisteredDisplayCount: LongInt;

{ A call into Display's adapter may be made: False (nothing to leave)
  while it has no driver; else LeaveDisplayDriver after. }
function EnterDisplayDriver(Display: PDisplay): Boolean;
procedure LeaveDisplayDriver(Display: PDisplay);
function DisplayIsDetached(Display: PDisplay): Boolean;
{ The first held or failing display the node of the current ledger
  owner registered, or nil: a driver started again registers its
  displays in the same order, each taking back the next. }
function DetachedDisplayOfCurrentOwner: PDisplay;
{ "display", then "display1", "display2"... }
procedure DisplayDeviceName(Number: LongInt; var Name: array of Char);

implementation

uses
  Runtime.Atomic,
  Runtime.Text,
  Kernel.LedgerOwners;

function EnterDisplayDriver(Display: PDisplay): Boolean;
begin
  { The count first: a hold that sets the state after it waits for this
    call; one that set it before is seen here. }
  AtomicIncrement(Display^.CallsInDriver);
  FullMemoryBarrier;
  Result := AtomicLoad(Display^.State) = DisplayAttached;
  if not Result then
    AtomicDecrement(Display^.CallsInDriver);
end;

procedure LeaveDisplayDriver(Display: PDisplay);
begin
  AtomicDecrement(Display^.CallsInDriver);
end;

function DisplayIsDetached(Display: PDisplay): Boolean;
begin
  Result := Display^.State <> DisplayAttached;
end;

function DetachedDisplayOfCurrentOwner: PDisplay;
var
  Owner: TLedgerOwner;
  Number: LongInt;
begin
  Result := nil;
  Owner := CurrentLedgerOwner;
  if Owner = LedgerOwnerKernel then
    Exit;
  for Number := 0 to RegisteredDisplayCount - 1 do
    if (Displays[Number]^.OwnerNode = Owner) and DisplayIsDetached(Displays[Number]) then
      Exit(Displays[Number]);
end;

procedure DisplayDeviceName(Number: LongInt; var Name: array of Char);
var
  Digits: TNumberText;
  Used: PtrUInt;
begin
  CopyText(@Name[0], 'display', Length(Name));
  if Number = 0 then
    Exit;
  Used := TextLength(@Name[0]);
  CopyText(@Name[Used], FormatDecimal(Number, Digits), PtrUInt(Length(Name)) - Used);
end;

end.
