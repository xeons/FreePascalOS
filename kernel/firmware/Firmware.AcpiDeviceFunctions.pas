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
  Device specific functions (_DSM, ACPI 6.5 section 9.1.1): a device's
  _DSM takes a UUID (as a 16-byte buffer, the UUID's first three fields
  little endian), a revision, a function index and a package of
  arguments. Function 0 answers which functions there are (a buffer of
  bits, bit N for function N).

  HID over I2C's is one of them: UUID 3CDFF6F7-4267-4555-AD05-B30A3D8938DE,
  revision 1, function 1 gives the register the device's HID descriptor
  is read from.

  Plain Pascal over the interpreter (host tested by tools/AcpiDeviceTest).
  Callers hold the interpreter's lock in the kernel.
}
unit Firmware.AcpiDeviceFunctions;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlNamespace;

type
  TAcpiUuid = array[0..15] of Byte;

const
  { 3CDFF6F7-4267-4555-AD05-B30A3D8938DE, as _DSM takes it. }
  HidOverI2cFunctionsUuid: TAcpiUuid = ($F7, $F6, $DF, $3C, $67, $42, $55, $45, $AD, $05, $B3, $0A, $3D, $89,
    $38, $DE);
  HidOverI2cFunctionsRevision = 1;
  HidOverI2cDescriptorFunction = 1;

{ Node's _DSM(Uuid, Revision, FunctionIndex, empty package) as an
  integer (a buffer's first eight bytes, little endian); False if the
  device has no _DSM or it returned neither. }
function EvaluateDeviceFunction(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord;
  out Number: QWord): Boolean;
{ Node's _DSM(Uuid, Revision, FunctionIndex, empty package) for what it
  does (acpi_evaluate_dsm's caller that only frees the answer): False
  if the device has no _DSM or its evaluation failed. }
function EvaluateDeviceFunctionStatus(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision,
  FunctionIndex: LongWord): Boolean;
{ Node's _DSM(Uuid, Revision, FunctionIndex, Data as a buffer) for what
  it does: Linux's acpi_evaluate_dsm with a "naked" buffer as argument
  4 (bmc150's DUAL250E). False if there is no _DSM or it failed. }
function EvaluateDeviceFunctionWithBuffer(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision,
  FunctionIndex: LongWord; Data: PByte; Length: LongWord): Boolean;
{ acpi_check_dsm: function 0's mask (an integer, or a buffer's first
  eight bytes) has bit 0 and every bit of Functions; False without a
  _DSM, for Functions 0, or another answer. }
function CheckDeviceFunctions(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision: LongWord;
  Functions: QWord): Boolean;
{ Whether _DSM says it has FunctionIndex (function 0's bits); a _DSM
  that does not answer function 0 is taken at its word (True). }
function DeviceFunctionIsSupported(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision,
  FunctionIndex: LongWord): Boolean;
{ The register of a HID over I2C device's HID descriptor; False if its
  _DSM does not say. }
function HidDescriptorRegister(Node: PAmlNode; out Register: Word): Boolean;

implementation

uses
  Firmware.AmlValues,
  Firmware.AmlInterpreter;

function EvaluateDeviceFunction(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord;
  out Number: QWord): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Data: PByte;
  Length: LongWord;
  Index: LongInt;
begin
  Result := False;
  Number := 0;
  if Node = nil then
    Exit;
  Method := FindChild(Node, SegmentOf('_DSM'));
  if Method = nil then
    Exit;
  Arguments[0] := MakeBufferFrom(@Uuid[0], SizeOf(Uuid));
  Arguments[1] := MakeInteger(Revision);
  Arguments[2] := MakeInteger(FunctionIndex);
  Arguments[3] := MakePackage(0);
  if EvaluateNode(Method, @Arguments[0], 4, Value) then
  begin
    if Value.Kind = AmlInteger then
    begin
      Number := Value.Integer;
      Result := True;
    end
    else if Value.Kind = AmlBuffer then
    begin
      Data := ValueData(Value);
      Length := ValueLength(Value);
      if Length > 8 then
        Length := 8;
      for Index := LongInt(Length) - 1 downto 0 do
        Number := (Number shl 8) or Data[Index];
      Result := Length > 0;
    end;
    ReleaseValue(Value);
  end;
  for Index := 0 to 3 do
    ReleaseValue(Arguments[Index]);
end;

function EvaluateDeviceFunctionStatus(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision,
  FunctionIndex: LongWord): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Index: LongInt;
begin
  Result := False;
  if Node = nil then
    Exit;
  Method := FindChild(Node, SegmentOf('_DSM'));
  if Method = nil then
    Exit;
  Arguments[0] := MakeBufferFrom(@Uuid[0], SizeOf(Uuid));
  Arguments[1] := MakeInteger(Revision);
  Arguments[2] := MakeInteger(FunctionIndex);
  Arguments[3] := MakePackage(0);
  Result := EvaluateNode(Method, @Arguments[0], 4, Value);
  if Result then
    ReleaseValue(Value);
  for Index := 0 to 3 do
    ReleaseValue(Arguments[Index]);
end;

function EvaluateDeviceFunctionWithBuffer(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision,
  FunctionIndex: LongWord; Data: PByte; Length: LongWord): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Index: LongInt;
begin
  Result := False;
  if Node = nil then
    Exit;
  Method := FindChild(Node, SegmentOf('_DSM'));
  if Method = nil then
    Exit;
  Arguments[0] := MakeBufferFrom(@Uuid[0], SizeOf(Uuid));
  Arguments[1] := MakeInteger(Revision);
  Arguments[2] := MakeInteger(FunctionIndex);
  Arguments[3] := MakeBufferFrom(Data, Length);
  Result := EvaluateNode(Method, @Arguments[0], 4, Value);
  if Result then
    ReleaseValue(Value);
  for Index := 0 to 3 do
    ReleaseValue(Arguments[Index]);
end;

function CheckDeviceFunctions(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision: LongWord;
  Functions: QWord): Boolean;
var
  Mask: QWord;
begin
  Result := False;
  if Functions = 0 then
    Exit;
  if not EvaluateDeviceFunction(Node, Uuid, Revision, 0, Mask) then
    Exit;
  Result := ((Mask and 1) <> 0) and ((Mask and Functions) = Functions);
end;

function DeviceFunctionIsSupported(Node: PAmlNode; constref Uuid: TAcpiUuid; Revision,
  FunctionIndex: LongWord): Boolean;
var
  Functions: QWord;
begin
  if not EvaluateDeviceFunction(Node, Uuid, Revision, 0, Functions) then
    Exit(True);
  { Bit 0 clear: the _DSM supports nothing for this UUID and revision,
    or it does not bother to say (some answer 0); then try anyway. }
  if (Functions and 1) = 0 then
    Exit(True);
  Result := (FunctionIndex < 64) and ((Functions and (QWord(1) shl FunctionIndex)) <> 0);
end;

function HidDescriptorRegister(Node: PAmlNode; out Register: Word): Boolean;
var
  Number: QWord;
begin
  Register := 0;
  Result := DeviceFunctionIsSupported(Node, HidOverI2cFunctionsUuid, HidOverI2cFunctionsRevision,
    HidOverI2cDescriptorFunction) and EvaluateDeviceFunction(Node, HidOverI2cFunctionsUuid,
    HidOverI2cFunctionsRevision, HidOverI2cDescriptorFunction, Number) and (Number <= $FFFF);
  if Result then
    Register := Word(Number);
end;

end.
