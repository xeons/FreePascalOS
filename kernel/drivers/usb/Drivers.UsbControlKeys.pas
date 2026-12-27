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
  USB control keys: the consumer and system control half of a HID
  interface (volume, media, brightness, sleep and power, the airplane
  mode key; Drivers.HidControlReports finds them in the descriptor and
  reads them out of reports). Drivers.UsbHid hands every report of the
  interface here; those with control fields are compared with the same
  report's last keys, and each key pressed or let go is an input event
  (InputEventKey, its KeyCode*, no character), for the display server
  and its shell to act on (Server.Hotkeys, Desktop.MediaKeys). Each
  press is logged ("[input] control key Volume Up").

  Control keys do not repeat (a key held is one press, as on other
  systems' consumer keys); a device that goes away or wakes from
  suspend lets go of what it held. Records are kept for the next
  device, as the keyboards' are.
}
unit Drivers.UsbControlKeys;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Drivers.HidControlReports;

const
  { Reports with control fields per interface (QMK: 3). }
  MaximumControlReports = 4;

type
  PReportKeys = ^TReportKeys;
  TReportKeys = record
    Id: Byte;
    Held: THidHeldControls;
  end;

  PUsbControlKeys = ^TUsbControlKeys;
  TUsbControlKeys = record
    Layout: THidControlLayout;
    Source: Word;
    Lock: TSpinLock;
    IsGone: Boolean;
    ReportCount: Integer;
    Reports: array[0..MaximumControlReports - 1] of TReportKeys;
  end;

{ Control keys for Layout's reports; nil if there are too many. }
function CreateUsbControlKeys(const Layout: THidControlLayout): PUsbControlKeys;
{ A report from the interface (dispatch level); others are ignored. }
procedure HandleUsbControlReport(Keys: PUsbControlKeys; Report: PByte; ReportLength: LongWord);
{ Every key held is let go (unplugged, or woken from suspend). }
procedure ReleaseUsbControlKeys(Keys: PUsbControlKeys);
{ Unplugged: released and kept for the next device. }
procedure StopUsbControlKeys(Keys: PUsbControlKeys);
{ Control keys pressed on every device so far. }
function UsbControlKeyCount: QWord;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.PriorityLevel,
  Io.ResourceLedger,
  Io.InputEvents,
  Debug.Output;

const
  MaximumControlKeySets = 16;

var
  Sets: array[0..MaximumControlKeySets - 1] of TUsbControlKeys;
  SetCount: Integer;
  SetsLock: TSpinLock;
  PressCount: QWord;

function UsbControlKeyCount: QWord;
begin
  Result := PressCount;
end;

function CreateUsbControlKeys(const Layout: THidControlLayout): PUsbControlKeys;
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
  Source: Word;
  IsNew: Boolean;
begin
  Result := nil;
  IsNew := False;
  PreviousLevel := AcquireSpinLock(SetsLock);
  for Index := 0 to SetCount - 1 do
    if Sets[Index].IsGone then
    begin
      Result := @Sets[Index];
      Break;
    end;
  if (Result = nil) and (SetCount < MaximumControlKeySets) then
  begin
    Result := @Sets[SetCount];
    Inc(SetCount);
    IsNew := True;
  end;
  if Result <> nil then
  begin
    { Taken: not gone, so no other call takes it. }
    Result^.IsGone := False;
    Result^.ReportCount := 0;
  end;
  ReleaseSpinLock(SetsLock, PreviousLevel);
  if Result = nil then
    Exit;
  if IsNew then
  begin
    Source := NewInputSource;
    Result^.Source := Source;
  end;
  PreviousLevel := AcquireSpinLock(Result^.Lock);
  Result^.Layout := Layout;
  ReleaseSpinLock(Result^.Lock, PreviousLevel);
  { The set is the pool's; the interface holds it until unplugged. }
  LedgerTake(DeviceLedgerInput, PtrUInt(Result), 0, 'USB control keys');
end;

procedure SendControlKey(Keys: PUsbControlKeys; Usage: LongWord; Pressed: Boolean);
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventKey;
  Event.Source := Keys^.Source;
  Event.Code := ControlKeyCode(Usage);
  if Event.Code = 0 then
    Exit;
  if Pressed then
    Event.Value := 1;
  AddInputEvent(Event);
end;

procedure LogPress(Usage: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('input');
  DebugWrite('control key ');
  DebugWrite(ControlUsageName(Usage));
  DebugWrite(' (usage ');
  DebugWriteHex(Usage shr 16, 2);
  DebugWrite(':');
  DebugWriteHex(Usage and $FFFF, 4);
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ The keys report Id held last; Keys' lock held. nil if there is no
  room for another report. }
function ReportKeysOf(Keys: PUsbControlKeys; Id: Byte): PReportKeys;
var
  Index: Integer;
begin
  for Index := 0 to Keys^.ReportCount - 1 do
    if Keys^.Reports[Index].Id = Id then
      Exit(@Keys^.Reports[Index]);
  if Keys^.ReportCount = MaximumControlReports then
    Exit(nil);
  Result := @Keys^.Reports[Keys^.ReportCount];
  ZeroMemory(Result, SizeOf(TReportKeys));
  Result^.Id := Id;
  Inc(Keys^.ReportCount);
end;

procedure HandleUsbControlReport(Keys: PUsbControlKeys; Report: PByte; ReportLength: LongWord);
var
  Held: THidHeldControls;
  Previous: PReportKeys;
  Index: Integer;
  PreviousLevel: TPriorityLevel;
  Pressed: THidHeldControls;
begin
  if (Keys = nil) or not ReadHeldControls(Keys^.Layout, Report, ReportLength, Held) then
    Exit;
  Pressed.Count := 0;
  PreviousLevel := AcquireSpinLock(Keys^.Lock);
  Previous := ReportKeysOf(Keys, ControlReportId(Keys^.Layout, Report, ReportLength));
  if (Previous <> nil) and not Keys^.IsGone then
  begin
    for Index := 0 to Previous^.Held.Count - 1 do
      if not HeldControlsHold(Held, Previous^.Held.Usages[Index]) then
        SendControlKey(Keys, Previous^.Held.Usages[Index], False);
    for Index := 0 to Held.Count - 1 do
      if not HeldControlsHold(Previous^.Held, Held.Usages[Index]) then
      begin
        SendControlKey(Keys, Held.Usages[Index], True);
        Pressed.Usages[Pressed.Count] := Held.Usages[Index];
        Inc(Pressed.Count);
        Inc(PressCount);
      end;
    Previous^.Held := Held;
  end;
  ReleaseSpinLock(Keys^.Lock, PreviousLevel);
  for Index := 0 to Pressed.Count - 1 do
    LogPress(Pressed.Usages[Index]);
end;

procedure ReleaseUsbControlKeys(Keys: PUsbControlKeys);
var
  Report: Integer;
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  if Keys = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Keys^.Lock);
  for Report := 0 to Keys^.ReportCount - 1 do
  begin
    for Index := 0 to Keys^.Reports[Report].Held.Count - 1 do
      SendControlKey(Keys, Keys^.Reports[Report].Held.Usages[Index], False);
    Keys^.Reports[Report].Held.Count := 0;
  end;
  ReleaseSpinLock(Keys^.Lock, PreviousLevel);
end;

procedure StopUsbControlKeys(Keys: PUsbControlKeys);
var
  PreviousLevel: TPriorityLevel;
  WasGone: Boolean;
begin
  if Keys = nil then
    Exit;
  ReleaseUsbControlKeys(Keys);
  PreviousLevel := AcquireSpinLock(SetsLock);
  WasGone := Keys^.IsGone;
  Keys^.IsGone := True;
  ReleaseSpinLock(SetsLock, PreviousLevel);
  if not WasGone then
    LedgerGive(DeviceLedgerInput, PtrUInt(Keys));
end;

end.
