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
  Telling the firmware that the operating system runs the USB4
  connection manager (ACPI specification 6.2.11.2 and 6.2.11.4).

  1. The platform-wide \_SB._OSC (UUID 0811B06E-4A27-44F9-8D60-
     3CBBC22E7B48, revision 1, two DWORDs): "native USB4 support"
     (support bit 18), first asked (query bit set) and then claimed with
     what the platform said it supports.
  2. Then the USB4 \_SB._OSC (UUID 23A0D13A-26AB-486C-9C5F-0FFA525A575A,
     revision 1, three DWORDs): control of USB3 (bit 0), DisplayPort
     (1), PCIe (2) tunneling and inter-domain (3). The platform answers
     with the controls it hands over.

  Firmware that runs its own connection manager (Intel's, in the host
  interface's firmware) stops it once the operating system has claimed
  native USB4 support; firmware that never got the claim keeps it, and
  the kernel's connection manager then leaves the domain alone.
}
unit Usb4.FirmwareHandover;

{$mode objfpc}
{$pointermath on}

interface

const
  Usb4ControlUsb3 = $1;
  Usb4ControlDisplayPort = $2;
  Usb4ControlPcie = $4;
  Usb4ControlInterDomain = $8;
  Usb4ControlAll = $F;

type
  TUsb4HandoverResult = (HandoverNoAcpi, HandoverNoOsc, HandoverPlatformRefused, HandoverUsb4OscFailed,
    HandoverGranted);

  TUsb4Handover = record
    Result: TUsb4HandoverResult;
    PlatformSupport: LongWord;
    Granted: LongWord;
  end;

{ Runs both handshakes (the AML interpreter locked meanwhile). }
procedure NegotiateUsb4Control(out Handover: TUsb4Handover);
function HandoverResultName(Value: TUsb4HandoverResult): PChar;

implementation

uses
  Firmware.AmlNamespace,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Io.AcpiNamespace;

const
  PlatformUuid: array[0..15] of Byte = (
    $6E, $B0, $11, $08, $27, $4A, $F9, $44, $8D, $60, $3C, $BB, $C2, $2E, $7B, $48);
  Usb4Uuid: array[0..15] of Byte = (
    $3A, $D1, $A0, $23, $AB, $26, $6C, $48, $9C, $5F, $0F, $FA, $52, $5A, $57, $5A);
  OscQuery = $1;
  OscErrorMask = $0E;
  PlatformNativeUsb4 = LongWord(1) shl 18;

function HandoverResultName(Value: TUsb4HandoverResult): PChar;
begin
  case Value of
    HandoverNoAcpi: Result := 'no ACPI namespace';
    HandoverNoOsc: Result := 'the firmware has no \_SB._OSC';
    HandoverPlatformRefused: Result := 'the platform did not grant native USB4 support';
    HandoverUsb4OscFailed: Result := 'the USB4 _OSC failed';
  else
    Result := 'granted';
  end;
end;

{ Evaluates \_SB._OSC with Words (Count DWORDs); the answer's DWORDs go
  back into Words. False if it could not be run or reported an error. }
function RunOsc(Scope: PAmlNode; Uuid: PByte; Words: PLongWord; Count: Integer): Boolean;
var
  Arguments: array[0..3] of TAmlValue;
  Answer: TAmlValue;
  Buffer: PLongWord;
  Index: Integer;
  Returned: PLongWord;
begin
  Result := False;
  Arguments[0] := MakeBufferFrom(Uuid, 16);
  Arguments[1] := MakeInteger(1);
  Arguments[2] := MakeInteger(Count);
  Arguments[3] := MakeBuffer(Count * 4);
  if (Arguments[0].Kind = AmlBuffer) and (Arguments[3].Kind = AmlBuffer) then
  begin
    Buffer := PLongWord(ValueData(Arguments[3]));
    for Index := 0 to Count - 1 do
      Buffer[Index] := Words[Index];
    if EvaluatePath(Scope, '_OSC', @Arguments[0], 4, Answer) then
    begin
      if (Answer.Kind = AmlBuffer) and (ValueLength(Answer) >= LongWord(Count) * 4) then
      begin
        Returned := PLongWord(ValueData(Answer));
        Result := (Returned[0] and OscErrorMask) = 0;
        for Index := 0 to Count - 1 do
          Words[Index] := Returned[Index];
      end;
      ReleaseValue(Answer);
    end;
  end;
  ReleaseValue(Arguments[0]);
  ReleaseValue(Arguments[3]);
end;

{ The handshakes; the interpreter is locked by the caller. }
procedure Negotiate(var Handover: TUsb4Handover);
var
  Bus: PAmlNode;
  Words: array[0..2] of LongWord;
  Supported: LongWord;
begin
  Bus := LookupText(NamespaceRoot, '\_SB');
  if (Bus = nil) or (FindChild(Bus, SegmentOf('_OSC')) = nil) then
  begin
    Handover.Result := HandoverNoOsc;
    Exit;
  end;
  Words[0] := OscQuery;
  Words[1] := PlatformNativeUsb4;
  Words[2] := 0;
  if not RunOsc(Bus, @PlatformUuid[0], @Words[0], 2) then
  begin
    Handover.Result := HandoverPlatformRefused;
    Exit;
  end;
  Supported := Words[1];
  Handover.PlatformSupport := Supported;
  if (Supported and PlatformNativeUsb4) = 0 then
  begin
    Handover.Result := HandoverPlatformRefused;
    Exit;
  end;
  Words[0] := 0;
  Words[1] := Supported;
  if not RunOsc(Bus, @PlatformUuid[0], @Words[0], 2) or ((Words[1] and PlatformNativeUsb4) = 0) then
  begin
    Handover.Result := HandoverPlatformRefused;
    Exit;
  end;
  Handover.PlatformSupport := Words[1];
  Words[0] := 0;
  Words[1] := 0;
  Words[2] := Usb4ControlAll;
  if not RunOsc(Bus, @Usb4Uuid[0], @Words[0], 3) then
  begin
    Handover.Result := HandoverUsb4OscFailed;
    Exit;
  end;
  Handover.Granted := Words[2] and Usb4ControlAll;
  Handover.Result := HandoverGranted;
end;

procedure NegotiateUsb4Control(out Handover: TUsb4Handover);
begin
  Handover.Result := HandoverNoAcpi;
  Handover.PlatformSupport := 0;
  Handover.Granted := 0;
  if not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Negotiate(Handover);
  UnlockAmlInterpreter;
end;

end.
