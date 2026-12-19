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
  A precision touchpad's input reports made into frames: the contacts of
  one scan, each in a slot of its own, positions in hundredths of a
  millimetre.

  A report carries as many contacts as its layout has finger
  collections (Drivers.HidDigitizer). The first report of a frame says
  how many contacts the frame has (Contact Count); when that is more
  than one report holds, the rest come in the next reports, whose
  Contact Count is 0 (hybrid mode). The frame is complete when that many
  contacts arrived; a report whose count is not 0 starts a new frame
  even if the last one is short (the device gave up on it). Finger
  slots in a report past the frame's contacts are ignored.

  Each contact keeps a slot (0 to MaximumTouchContacts - 1) for as long
  as its contact identifier stays; a contact reported with its tip
  switch off is lifted, as is one the device stops reporting without
  saying so: both come in the frame once more, not touching, so whoever
  follows the slots sees every finger go. Contacts beyond the slots are
  dropped.

  Plain Pascal (host tested by tools/TouchpadTest).
}
unit Drivers.TouchpadFrames;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidFieldTable,
  Drivers.HidDigitizer;

const
  FrameSlots = 10;
  { Without a physical size: so many logical units a millimetre. }
  AssumedUnitsPerMillimetre = 10;

type
  TFrameContact = record
    Slot: Integer;
    Touching: Boolean;
    Confident: Boolean;
    { Hundredths of a millimetre. }
    X: LongInt;
    Y: LongInt;
    Width: LongInt;
    Height: LongInt;
    { 0 to 255, 0 unknown. }
    Pressure: LongInt;
  end;

  TTouchpadFrame = record
    ContactCount: Integer;
    Contacts: array[0..FrameSlots - 1] of TFrameContact;
    { Bit 0 the first button (a clickpad's surface), bit 1 the second,
      bit 2 the third. }
    Buttons: LongWord;
    ScanTime: LongWord;
    { How many of the contacts touch. }
    Touching: Integer;
  end;

  TSlotState = record
    InUse: Boolean;
    ContactId: LongInt;
    { Reported in the frame being assembled. }
    Seen: Boolean;
  end;

  TTouchpadAssembler = record
    Layout: TTouchpadLayout;
    WidthHundredthsMm: LongWord;
    HeightHundredthsMm: LongWord;
    Slots: array[0..FrameSlots - 1] of TSlotState;
    Pending: TTouchpadFrame;
    { Contacts the frame being assembled said it has, and has so far. }
    Expected: Integer;
    Arrived: Integer;
    Assembling: Boolean;
    FramesMade: QWord;
    ReportsDropped: QWord;
  end;

procedure InitializeTouchpadAssembler(out Assembler: TTouchpadAssembler; constref Layout: TTouchpadLayout);
{ One input report (Report: its first byte the id when ids are used).
  True if it completed a frame (in Frame). }
function AddTouchpadReport(var Assembler: TTouchpadAssembler; Report: PByte; Length: LongWord;
  out Frame: TTouchpadFrame): Boolean;
{ Every finger lifted (the device stopped, or the system woke): a frame
  with every slot in use let go; False if none was. }
function ReleaseAllContacts(var Assembler: TTouchpadAssembler; out Frame: TTouchpadFrame): Boolean;

implementation

procedure ZeroBytes(Target: Pointer; Count: PtrUInt);
var
  Bytes: PByte;
begin
  Bytes := PByte(Target);
  while Count > 0 do
  begin
    Bytes^ := 0;
    Inc(Bytes);
    Dec(Count);
  end;
end;

procedure InitializeTouchpadAssembler(out Assembler: TTouchpadAssembler; constref Layout: TTouchpadLayout);
var
  SpanX: Int64;
  SpanY: Int64;
begin
  ZeroBytes(@Assembler, SizeOf(Assembler));
  Assembler.Layout := Layout;
  SpanX := Int64(Layout.LogicalMaximumX) - Layout.LogicalMinimumX;
  SpanY := Int64(Layout.LogicalMaximumY) - Layout.LogicalMinimumY;
  Assembler.WidthHundredthsMm := Layout.WidthHundredthsMm;
  Assembler.HeightHundredthsMm := Layout.HeightHundredthsMm;
  if (Assembler.WidthHundredthsMm = 0) and (SpanX > 0) then
    Assembler.WidthHundredthsMm := LongWord(SpanX * 100 div AssumedUnitsPerMillimetre);
  if (Assembler.HeightHundredthsMm = 0) and (SpanY > 0) then
    Assembler.HeightHundredthsMm := LongWord(SpanY * 100 div AssumedUnitsPerMillimetre);
end;

{ Logical Value across Minimum-Maximum as hundredths of a millimetre of
  Size. }
function Scaled(Value, Minimum, Maximum: LongInt; Size: LongWord): LongInt;
var
  Span: Int64;
begin
  Span := Int64(Maximum) - Minimum;
  if Span <= 0 then
    Exit(0);
  if Value < Minimum then
    Value := Minimum;
  if Value > Maximum then
    Value := Maximum;
  Result := LongInt((Int64(Value) - Minimum) * Size div Span);
end;

{ The size fields' units: their own physical range if they have one,
  else the X axis's. }
function ScaledSize(constref Field: TTouchField; Value: LongInt; constref Assembler: TTouchpadAssembler;
  Horizontal: Boolean): LongInt;
var
  Physical: LongWord;
begin
  if not Field.Present then
    Exit(0);
  Physical := PhysicalHundredthsMm(Field.Field);
  if Physical > 0 then
    Exit(Scaled(Value, Field.Field.LogicalMinimum, Field.Field.LogicalMaximum, Physical));
  if Horizontal then
    Result := Scaled(Value + Assembler.Layout.LogicalMinimumX, Assembler.Layout.LogicalMinimumX,
      Assembler.Layout.LogicalMaximumX, Assembler.WidthHundredthsMm)
  else
    Result := Scaled(Value + Assembler.Layout.LogicalMinimumY, Assembler.Layout.LogicalMinimumY,
      Assembler.Layout.LogicalMaximumY, Assembler.HeightHundredthsMm);
end;

function FieldValue(constref Field: TTouchField; Data: PByte; Length: LongWord; Default: LongInt): LongInt;
begin
  if Field.Present then
    Result := ReadFieldValue(Field.Field, Data, Length)
  else
    Result := Default;
end;

function SlotOf(var Assembler: TTouchpadAssembler; ContactId: LongInt): Integer;
var
  Index: Integer;
begin
  for Index := 0 to FrameSlots - 1 do
    if Assembler.Slots[Index].InUse and (Assembler.Slots[Index].ContactId = ContactId) then
      Exit(Index);
  for Index := 0 to FrameSlots - 1 do
    if not Assembler.Slots[Index].InUse then
    begin
      Assembler.Slots[Index].InUse := True;
      Assembler.Slots[Index].ContactId := ContactId;
      Exit(Index);
    end;
  Result := -1;
end;

procedure AddContact(var Assembler: TTouchpadAssembler; constref Contact: TFrameContact);
var
  Index: Integer;
begin
  { A contact reported twice in a frame: the later report wins. }
  for Index := 0 to Assembler.Pending.ContactCount - 1 do
    if Assembler.Pending.Contacts[Index].Slot = Contact.Slot then
    begin
      Assembler.Pending.Contacts[Index] := Contact;
      Exit;
    end;
  if Assembler.Pending.ContactCount < FrameSlots then
  begin
    Assembler.Pending.Contacts[Assembler.Pending.ContactCount] := Contact;
    Inc(Assembler.Pending.ContactCount);
  end;
end;

procedure ReadFinger(var Assembler: TTouchpadAssembler; constref Finger: TFingerFields; Data: PByte;
  Length: LongWord);
var
  Contact: TFrameContact;
  ContactId: LongInt;
  Slot: Integer;
  Pressure: LongInt;
  Span: Int64;
begin
  ContactId := FieldValue(Finger.ContactId, Data, Length, 0);
  Slot := SlotOf(Assembler, ContactId);
  if Slot < 0 then
    Exit;
  Assembler.Slots[Slot].Seen := True;
  ZeroBytes(@Contact, SizeOf(Contact));
  Contact.Slot := Slot;
  Contact.Touching := FieldValue(Finger.TipSwitch, Data, Length, 1) <> 0;
  Contact.Confident := FieldValue(Finger.Confidence, Data, Length, 1) <> 0;
  Contact.X := Scaled(ReadFieldValue(Finger.X.Field, Data, Length), Assembler.Layout.LogicalMinimumX,
    Assembler.Layout.LogicalMaximumX, Assembler.WidthHundredthsMm);
  Contact.Y := Scaled(ReadFieldValue(Finger.Y.Field, Data, Length), Assembler.Layout.LogicalMinimumY,
    Assembler.Layout.LogicalMaximumY, Assembler.HeightHundredthsMm);
  Contact.Width := ScaledSize(Finger.Width, FieldValue(Finger.Width, Data, Length, 0), Assembler, True);
  Contact.Height := ScaledSize(Finger.Height, FieldValue(Finger.Height, Data, Length, 0), Assembler, False);
  if Finger.Pressure.Present then
  begin
    Pressure := ReadFieldValue(Finger.Pressure.Field, Data, Length);
    Span := Int64(Finger.Pressure.Field.LogicalMaximum) - Finger.Pressure.Field.LogicalMinimum;
    if Span > 0 then
      Contact.Pressure := LongInt((Int64(Pressure) - Finger.Pressure.Field.LogicalMinimum) * 255 div Span);
  end;
  AddContact(Assembler, Contact);
end;

{ The frame is done: contacts the device stopped reporting are let go,
  lifted ones free their slots. }
procedure FinishFrame(var Assembler: TTouchpadAssembler; out Frame: TTouchpadFrame);
var
  Index: Integer;
  Lifted: TFrameContact;
begin
  for Index := 0 to FrameSlots - 1 do
    if Assembler.Slots[Index].InUse and not Assembler.Slots[Index].Seen then
    begin
      ZeroBytes(@Lifted, SizeOf(Lifted));
      Lifted.Slot := Index;
      AddContact(Assembler, Lifted);
    end;
  Frame := Assembler.Pending;
  Frame.Touching := 0;
  for Index := 0 to Frame.ContactCount - 1 do
    if Frame.Contacts[Index].Touching then
      Inc(Frame.Touching)
    else
      Assembler.Slots[Frame.Contacts[Index].Slot].InUse := False;
  for Index := 0 to FrameSlots - 1 do
    Assembler.Slots[Index].Seen := False;
  Assembler.Assembling := False;
  Inc(Assembler.FramesMade);
end;

procedure StartFrame(var Assembler: TTouchpadAssembler; Expected: Integer);
var
  Index: Integer;
begin
  ZeroBytes(@Assembler.Pending, SizeOf(Assembler.Pending));
  for Index := 0 to FrameSlots - 1 do
    Assembler.Slots[Index].Seen := False;
  Assembler.Expected := Expected;
  Assembler.Arrived := 0;
  Assembler.Assembling := True;
end;

function AddTouchpadReport(var Assembler: TTouchpadAssembler; Report: PByte; Length: LongWord;
  out Frame: TTouchpadFrame): Boolean;
var
  Data: PByte;
  DataLength: LongWord;
  Count: LongInt;
  Finger: Integer;
  Button: Integer;
  Input: ^TTouchpadInputLayout;
begin
  Result := False;
  ZeroBytes(@Frame, SizeOf(Frame));
  Input := @Assembler.Layout.Input;
  Data := Report;
  DataLength := Length;
  if Assembler.Layout.UsesReportIds then
  begin
    if (Length < 1) or (Report[0] <> Input^.ReportId) then
    begin
      Inc(Assembler.ReportsDropped);
      Exit;
    end;
    Data := Report + 1;
    DataLength := Length - 1;
  end;
  if Input^.ContactCount.Present then
    Count := ReadFieldValue(Input^.ContactCount.Field, Data, DataLength)
  else
    Count := Input^.FingerCount;
  if (Count > 0) or not Assembler.Assembling then
  begin
    { A new frame (an unfinished one is given up). }
    if Count < 0 then
      Count := 0;
    StartFrame(Assembler, Count);
  end;
  for Finger := 0 to Input^.FingerCount - 1 do
  begin
    if Assembler.Arrived >= Assembler.Expected then
      Break;
    ReadFinger(Assembler, Input^.Fingers[Finger], Data, DataLength);
    Inc(Assembler.Arrived);
  end;
  for Button := 1 to MaximumTouchpadButtons do
    if Input^.Buttons[Button].Present and (ReadFieldValue(Input^.Buttons[Button].Field, Data, DataLength) <> 0) then
      Assembler.Pending.Buttons := Assembler.Pending.Buttons or (LongWord(1) shl (Button - 1));
  if Input^.ScanTime.Present then
    Assembler.Pending.ScanTime := LongWord(ReadFieldValue(Input^.ScanTime.Field, Data, DataLength)) and $FFFF;
  if Assembler.Arrived < Assembler.Expected then
    Exit;
  FinishFrame(Assembler, Frame);
  Result := True;
end;

function ReleaseAllContacts(var Assembler: TTouchpadAssembler; out Frame: TTouchpadFrame): Boolean;
var
  Index: Integer;
  Any: Boolean;
begin
  Any := False;
  for Index := 0 to FrameSlots - 1 do
    Any := Any or Assembler.Slots[Index].InUse;
  StartFrame(Assembler, 0);
  FinishFrame(Assembler, Frame);
  Result := Any;
end;

end.
