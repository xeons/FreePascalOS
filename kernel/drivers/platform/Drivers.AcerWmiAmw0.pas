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
  acer-wmi's AMW0 interface, as Linux 7.3.7's acer-wmi.c has it (the
  Wistron-based machines from before WMID): wmab_execute, method 1 of
  AMW0_GUID1 with the four registers EAX, EBX, ECX, EDX (16 bytes) in,
  five (20 bytes) out; AMW0_get_u32 reads the embedded controller (the
  mail LED 0Ah bit 7; WLAN by the wireless quirk: 1 7Bh bit 0, 2 71h
  bit 0, 3 78h bit 0, else 0Ah bit 2; Bluetooth 0Ah bit 4; brightness
  83h); AMW0_set_u32 writes EAX 9610h (ACER_AMW0_WRITE), EBX the value
  in bit 8 and the device's mask (mail LED 31h, WLAN 35h, Bluetooth
  34h), the brightness straight to the controller's 83h;
  AMW0_set_capabilities (the strange AMW0_GUID2 machines: WLAN unless
  the model is unknown and one of norfkill_ids is there; else EBX A235h
  answers WLAN in EAX bit 0, EBX 0234h Bluetooth, and the brightness
  unless the quirk says -1); AMW0_find_mailled (EAX 86h: the mail LED in
  the fifth register's bit 0). Passive level.
}
unit Drivers.AcerWmiAmw0;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.AcerWmiQuirks;

const
  AcerAmw0Guid1 = '67C3371D-95A3-4C37-BB61-DD47B491DAAB';
  AcerAmw0Guid2 = '431F16ED-0C2B-444C-B267-27DEB140CF9C';

type
  { struct wmab_ret. }
  TAcerAmw0Answer = record
    Eax, Ebx, Ecx, Edx, Eex: LongWord;
  end;

{ wmab_execute; WantAnswer: the answer must be a 20-byte buffer. }
function ExecuteAmw0(Eax, Ebx, Ecx, Edx: LongWord; WantAnswer: Boolean; out Answer: TAcerAmw0Answer): Boolean;
{ AMW0_get_u32 and AMW0_set_u32 for one AcerCap* bit. }
function GetAmw0Value(Acer: PAcerInterface; Capability: LongWord; out Value: LongWord): Boolean;
function SetAmw0Value(Acer: PAcerInterface; Capability, Value: LongWord): Boolean;
function SetAmw0Capabilities(Acer: PAcerInterface): Boolean;
function FindAmw0MailLed(Acer: PAcerInterface): Boolean;
{ The 16 bytes wmab_execute sends, the registers in order, little-endian. }
procedure EncodeAmw0Registers(Eax, Ebx, Ecx, Edx: LongWord; Bytes: PByte);
function DecodeAmw0Answer(Bytes: PByte; Length: LongWord; out Answer: TAcerAmw0Answer): Boolean;

implementation

uses
  Runtime.Memory,
  Io.AcpiNamespace,
  Io.AcpiEmbeddedController,
  Io.PlatformDevices,
  Drivers.WmiBlocks;

const
  Amw0Write = $9610;
  Amw0WirelessMask = $35;
  Amw0BluetoothMask = $34;
  Amw0MailLedMask = $31;
  AnswerLength = 20;

  NoRfkillCount = 5;
  NoRfkillIds: array[0..NoRfkillCount - 1] of PChar = ('VPC2004', 'IBM0068', 'LEN0068', 'SNY5001', 'HPQ6601');

procedure PutValue(Bytes: PByte; Value: LongWord);
begin
  Bytes[0] := Byte(Value);
  Bytes[1] := Byte(Value shr 8);
  Bytes[2] := Byte(Value shr 16);
  Bytes[3] := Byte(Value shr 24);
end;

function TakeValue(Bytes: PByte): LongWord;
begin
  Result := LongWord(Bytes[0]) or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or
    (LongWord(Bytes[3]) shl 24);
end;

procedure EncodeAmw0Registers(Eax, Ebx, Ecx, Edx: LongWord; Bytes: PByte);
begin
  PutValue(@Bytes[0], Eax);
  PutValue(@Bytes[4], Ebx);
  PutValue(@Bytes[8], Ecx);
  PutValue(@Bytes[12], Edx);
end;

function DecodeAmw0Answer(Bytes: PByte; Length: LongWord; out Answer: TAcerAmw0Answer): Boolean;
begin
  ZeroMemory(@Answer, SizeOf(Answer));
  Result := Length = AnswerLength;
  if not Result then
    Exit;
  Answer.Eax := TakeValue(@Bytes[0]);
  Answer.Ebx := TakeValue(@Bytes[4]);
  Answer.Ecx := TakeValue(@Bytes[8]);
  Answer.Edx := TakeValue(@Bytes[12]);
  Answer.Eex := TakeValue(@Bytes[16]);
end;

function ExecuteAmw0(Eax, Ebx, Ecx, Edx: LongWord; WantAnswer: Boolean; out Answer: TAcerAmw0Answer): Boolean;
var
  Input: array[0..15] of Byte;
  Output: TWmiData;
begin
  ZeroMemory(@Answer, SizeOf(Answer));
  EncodeAmw0Registers(Eax, Ebx, Ecx, Edx, @Input[0]);
  Result := WmiEvaluateMethodByGuid(AcerAmw0Guid1, 0, 1, @Input[0], SizeOf(Input), Output);
  if Result and WantAnswer then
    Result := (Output.Kind = WmiDataBuffer) and DecodeAmw0Answer(@Output.Bytes[0], Output.Length, Answer);
end;

{ ec_read, serialised with the interpreter's own use of the controller. }
function ReadController(Address: Byte; out Value: Byte): Boolean;
var
  Wide: QWord;
begin
  LockAmlInterpreter;
  Result := ReadEmbeddedControllerAddress(Address, 8, Wide);
  UnlockAmlInterpreter;
  Value := Byte(Wide);
end;

function WriteController(Address, Value: Byte): Boolean;
begin
  LockAmlInterpreter;
  Result := WriteEmbeddedControllerAddress(Address, 8, Value);
  UnlockAmlInterpreter;
end;

function GetAmw0Value(Acer: PAcerInterface; Capability: LongWord; out Value: LongWord): Boolean;
var
  Raw: Byte;
begin
  Value := 0;
  Result := False;
  case Capability of
    AcerCapMailLed:
      begin
        Result := ReadController($0A, Raw);
        Value := (Raw shr 7) and 1;
      end;
    AcerCapWireless:
      case Acer^.Quirks.Wireless of
        1:
          begin
            Result := ReadController($7B, Raw);
            Value := Raw and 1;
          end;
        2:
          begin
            Result := ReadController($71, Raw);
            Value := Raw and 1;
          end;
        3:
          begin
            Result := ReadController($78, Raw);
            Value := Raw and 1;
          end;
      else
        Result := ReadController($0A, Raw);
        Value := (Raw shr 2) and 1;
      end;
    AcerCapBluetooth:
      begin
        Result := ReadController($0A, Raw);
        Value := (Raw shr 4) and 1;
      end;
    AcerCapBrightness:
      begin
        Result := ReadController($83, Raw);
        Value := Raw;
      end;
  end;
  if not Result then
    Value := 0;
end;

function SetAmw0Value(Acer: PAcerInterface; Capability, Value: LongWord): Boolean;
var
  Ebx: LongWord;
  Answer: TAcerAmw0Answer;
begin
  Result := False;
  if Value <> 0 then
    Ebx := 1 shl 8
  else
    Ebx := 0;
  case Capability of
    AcerCapMailLed:
      begin
        if Value > 1 then
          Exit;
        Ebx := Ebx or Amw0MailLedMask;
      end;
    AcerCapWireless:
      begin
        if Value > 1 then
          Exit;
        Ebx := Ebx or Amw0WirelessMask;
      end;
    AcerCapBluetooth:
      begin
        if Value > 1 then
          Exit;
        Ebx := Ebx or Amw0BluetoothMask;
      end;
    AcerCapBrightness:
      begin
        if Value > Acer^.MaxBrightness then
          Exit;
        Exit(WriteController($83, Byte(Value)));
      end;
  else
    Exit;
  end;
  Result := ExecuteAmw0(Amw0Write, Ebx, 0, 0, False, Answer);
end;

{ AMW0_set_cap_acpi_check_device. }
function NoRfkillDevicePresent: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to NoRfkillCount - 1 do
    if FindPlatformDevice(NoRfkillIds[Index], 0) >= 0 then
      Exit(True);
  Result := False;
end;

function SetAmw0Capabilities(Acer: PAcerInterface): Boolean;
var
  Answer: TAcerAmw0Answer;
begin
  if WmiHasGuid(AcerAmw0Guid2) then
  begin
    if Acer^.QuirksKnown or not NoRfkillDevicePresent then
      Acer^.Capability := Acer^.Capability or AcerCapWireless;
    Exit(True);
  end;
  Result := ExecuteAmw0(Amw0Write, ($A2 shl 8) or Amw0WirelessMask, 0, 0, True, Answer);
  if not Result then
    Exit;
  if (Answer.Eax and 1) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapWireless;
  Result := ExecuteAmw0(Amw0Write, (2 shl 8) or Amw0BluetoothMask, 0, 0, True, Answer);
  if not Result then
    Exit;
  if (Answer.Eax and 1) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapBluetooth;
  { All Wistron-based machines appear to keep the brightness in the
    same controller register. }
  if Acer^.Quirks.Brightness >= 0 then
    Acer^.Capability := Acer^.Capability or AcerCapBrightness;
end;

function FindAmw0MailLed(Acer: PAcerInterface): Boolean;
var
  Answer: TAcerAmw0Answer;
begin
  Result := ExecuteAmw0($86, 0, 0, 0, True, Answer);
  if Result and ((Answer.Eex and 1) <> 0) then
    Acer^.Capability := Acer^.Capability or AcerCapMailLed;
end;

end.
