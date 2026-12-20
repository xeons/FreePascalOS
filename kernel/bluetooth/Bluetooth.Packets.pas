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
  Building and reading Bluetooth packets: a writer and a reader over a
  byte buffer (little endian, as everything on HCI, L2CAP, SDP's
  lengths aside, and SMP is), HCI commands, the headers of HCI events
  and ACL packets, and what Command Complete and Command Status carry.

  A writer that runs out of room, or a reader that runs out of bytes,
  remembers it (Failed) and goes on harmlessly, so a whole packet is
  built or read and checked once at the end.
}
unit Bluetooth.Packets;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Definitions;

type
  TPacketWriter = record
    Data: PByte;
    Capacity: LongWord;
    Length: LongWord;
    Failed: Boolean;
  end;

  TPacketReader = record
    Data: PByte;
    Length: LongWord;
    Position: LongWord;
    Failed: Boolean;
  end;

  { What a Command Complete or Command Status event says. }
  TCommandResult = record
    IsStatus: Boolean;
    { Commands the controller takes now (Num_HCI_Command_Packets). }
    Credits: Byte;
    Opcode: Word;
    { The status (the first return parameter of a Command Complete). }
    Status: Byte;
    { The return parameters, status included (Command Complete). }
    Parameters: PByte;
    ParameterLength: LongWord;
  end;

  TAclHeader = record
    Handle: Word;
    Boundary: Byte;
    Broadcast: Byte;
    Length: Word;
  end;

procedure StartWriter(out Writer: TPacketWriter; Data: PByte; Capacity: LongWord);
procedure PutByte(var Writer: TPacketWriter; Value: Byte);
procedure PutWord(var Writer: TPacketWriter; Value: Word);
procedure PutLongWord(var Writer: TPacketWriter; Value: LongWord);
procedure PutQWord(var Writer: TPacketWriter; Value: QWord);
procedure PutBytes(var Writer: TPacketWriter; Source: PByte; Count: LongWord);
procedure PutZeros(var Writer: TPacketWriter; Count: LongWord);
procedure PutAddress(var Writer: TPacketWriter; const Address: TBluetoothAddress);
{ Big endian, for SDP and AVDTP fields that are. }
procedure PutWordBigEndian(var Writer: TPacketWriter; Value: Word);
procedure PutLongWordBigEndian(var Writer: TPacketWriter; Value: LongWord);
{ Overwrites a little endian word already written at Offset. }
procedure PatchWord(var Writer: TPacketWriter; Offset: LongWord; Value: Word);

procedure StartReader(out Reader: TPacketReader; Data: PByte; Length: LongWord);
function TakeByte(var Reader: TPacketReader): Byte;
function TakeWord(var Reader: TPacketReader): Word;
function TakeLongWord(var Reader: TPacketReader): LongWord;
function TakeQWord(var Reader: TPacketReader): QWord;
function TakeWordBigEndian(var Reader: TPacketReader): Word;
function TakeLongWordBigEndian(var Reader: TPacketReader): LongWord;
procedure TakeBytes(var Reader: TPacketReader; Destination: PByte; Count: LongWord);
procedure TakeAddress(var Reader: TPacketReader; out Address: TBluetoothAddress);
procedure SkipBytes(var Reader: TPacketReader; Count: LongWord);
function RemainingBytes(const Reader: TPacketReader): LongWord;
function CurrentPointer(const Reader: TPacketReader): PByte;

function ReadWordAt(Data: PByte): Word;
function ReadLongWordAt(Data: PByte): LongWord;
procedure WriteWordAt(Data: PByte; Value: Word);
procedure WriteLongWordAt(Data: PByte; Value: LongWord);

{ An HCI command packet (opcode, length, parameters) in Buffer; returns
  its length, 0 if it does not fit or the parameters exceed 255 bytes. }
function BuildHciCommand(Buffer: PByte; Capacity: LongWord; Opcode: Word; Parameters: PByte;
  ParameterLength: LongWord): LongWord;
{ The event code and parameters of a whole event packet; False if the
  packet is shorter than its header says. }
function ParseHciEvent(Packet: PByte; Length: LongWord; out Code: Byte; out Parameters: PByte;
  out ParameterLength: LongWord): Boolean;
{ A Command Complete or Command Status event's contents; False for other
  events or a short one. }
function ParseCommandResult(Code: Byte; Parameters: PByte; ParameterLength: LongWord;
  out CommandResult: TCommandResult): Boolean;

{ The ACL header word pair. }
procedure WriteAclHeader(Buffer: PByte; Handle: Word; Boundary: Byte; Length: Word);
function ParseAclHeader(Packet: PByte; Length: LongWord; out Header: TAclHeader): Boolean;

{ OGF and OCF of an opcode. }
function OpcodeGroup(Opcode: Word): Word;
function OpcodeCommand(Opcode: Word): Word;

implementation

uses
  Runtime.Memory;

procedure StartWriter(out Writer: TPacketWriter; Data: PByte; Capacity: LongWord);
begin
  Writer.Data := Data;
  Writer.Capacity := Capacity;
  Writer.Length := 0;
  Writer.Failed := False;
end;

function Room(var Writer: TPacketWriter; Count: LongWord): Boolean;
begin
  Result := not Writer.Failed and (Writer.Length + Count <= Writer.Capacity);
  if not Result then
    Writer.Failed := True;
end;

procedure PutByte(var Writer: TPacketWriter; Value: Byte);
begin
  if Room(Writer, 1) then
  begin
    Writer.Data[Writer.Length] := Value;
    Inc(Writer.Length);
  end;
end;

procedure PutWord(var Writer: TPacketWriter; Value: Word);
begin
  PutByte(Writer, Byte(Value));
  PutByte(Writer, Byte(Value shr 8));
end;

procedure PutLongWord(var Writer: TPacketWriter; Value: LongWord);
begin
  PutWord(Writer, Word(Value));
  PutWord(Writer, Word(Value shr 16));
end;

procedure PutQWord(var Writer: TPacketWriter; Value: QWord);
begin
  PutLongWord(Writer, LongWord(Value));
  PutLongWord(Writer, LongWord(Value shr 32));
end;

procedure PutBytes(var Writer: TPacketWriter; Source: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  if (Count = 0) or not Room(Writer, Count) then
    Exit;
  for Index := 0 to Count - 1 do
    Writer.Data[Writer.Length + Index] := Source[Index];
  Inc(Writer.Length, Count);
end;

procedure PutZeros(var Writer: TPacketWriter; Count: LongWord);
var
  Index: LongWord;
begin
  if (Count = 0) or not Room(Writer, Count) then
    Exit;
  for Index := 0 to Count - 1 do
    Writer.Data[Writer.Length + Index] := 0;
  Inc(Writer.Length, Count);
end;

procedure PutAddress(var Writer: TPacketWriter; const Address: TBluetoothAddress);
begin
  PutBytes(Writer, @Address[0], 6);
end;

procedure PutWordBigEndian(var Writer: TPacketWriter; Value: Word);
begin
  PutByte(Writer, Byte(Value shr 8));
  PutByte(Writer, Byte(Value));
end;

procedure PutLongWordBigEndian(var Writer: TPacketWriter; Value: LongWord);
begin
  PutWordBigEndian(Writer, Word(Value shr 16));
  PutWordBigEndian(Writer, Word(Value));
end;

procedure PatchWord(var Writer: TPacketWriter; Offset: LongWord; Value: Word);
begin
  if Offset + 2 <= Writer.Length then
    WriteWordAt(Writer.Data + Offset, Value);
end;

procedure StartReader(out Reader: TPacketReader; Data: PByte; Length: LongWord);
begin
  Reader.Data := Data;
  Reader.Length := Length;
  Reader.Position := 0;
  Reader.Failed := False;
end;

function Available(var Reader: TPacketReader; Count: LongWord): Boolean;
begin
  Result := not Reader.Failed and (Reader.Position + Count <= Reader.Length);
  if not Result then
    Reader.Failed := True;
end;

function TakeByte(var Reader: TPacketReader): Byte;
begin
  Result := 0;
  if Available(Reader, 1) then
  begin
    Result := Reader.Data[Reader.Position];
    Inc(Reader.Position);
  end;
end;

function TakeWord(var Reader: TPacketReader): Word;
begin
  Result := TakeByte(Reader);
  Result := Result or (Word(TakeByte(Reader)) shl 8);
end;

function TakeLongWord(var Reader: TPacketReader): LongWord;
begin
  Result := TakeWord(Reader);
  Result := Result or (LongWord(TakeWord(Reader)) shl 16);
end;

function TakeQWord(var Reader: TPacketReader): QWord;
begin
  Result := TakeLongWord(Reader);
  Result := Result or (QWord(TakeLongWord(Reader)) shl 32);
end;

function TakeWordBigEndian(var Reader: TPacketReader): Word;
begin
  Result := Word(TakeByte(Reader)) shl 8;
  Result := Result or TakeByte(Reader);
end;

function TakeLongWordBigEndian(var Reader: TPacketReader): LongWord;
begin
  Result := LongWord(TakeWordBigEndian(Reader)) shl 16;
  Result := Result or TakeWordBigEndian(Reader);
end;

procedure TakeBytes(var Reader: TPacketReader; Destination: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  if Count = 0 then
    Exit;
  if not Available(Reader, Count) then
  begin
    for Index := 0 to Count - 1 do
      Destination[Index] := 0;
    Exit;
  end;
  for Index := 0 to Count - 1 do
    Destination[Index] := Reader.Data[Reader.Position + Index];
  Inc(Reader.Position, Count);
end;

procedure TakeAddress(var Reader: TPacketReader; out Address: TBluetoothAddress);
begin
  TakeBytes(Reader, @Address[0], 6);
end;

procedure SkipBytes(var Reader: TPacketReader; Count: LongWord);
begin
  if Available(Reader, Count) then
    Inc(Reader.Position, Count);
end;

function RemainingBytes(const Reader: TPacketReader): LongWord;
begin
  if Reader.Failed or (Reader.Position >= Reader.Length) then
    Result := 0
  else
    Result := Reader.Length - Reader.Position;
end;

function CurrentPointer(const Reader: TPacketReader): PByte;
begin
  Result := Reader.Data + Reader.Position;
end;

function ReadWordAt(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLongWordAt(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure WriteWordAt(Data: PByte; Value: Word);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
end;

procedure WriteLongWordAt(Data: PByte; Value: LongWord);
begin
  WriteWordAt(Data, Word(Value));
  WriteWordAt(Data + 2, Word(Value shr 16));
end;

function BuildHciCommand(Buffer: PByte; Capacity: LongWord; Opcode: Word; Parameters: PByte;
  ParameterLength: LongWord): LongWord;
var
  Writer: TPacketWriter;
begin
  Result := 0;
  if ParameterLength > 255 then
    Exit;
  StartWriter(Writer, Buffer, Capacity);
  PutWord(Writer, Opcode);
  PutByte(Writer, Byte(ParameterLength));
  PutBytes(Writer, Parameters, ParameterLength);
  if not Writer.Failed then
    Result := Writer.Length;
end;

function ParseHciEvent(Packet: PByte; Length: LongWord; out Code: Byte; out Parameters: PByte;
  out ParameterLength: LongWord): Boolean;
begin
  Code := 0;
  Parameters := nil;
  ParameterLength := 0;
  if Length < HciEventHeaderLength then
    Exit(False);
  Code := Packet[0];
  ParameterLength := Packet[1];
  if HciEventHeaderLength + ParameterLength > Length then
    Exit(False);
  Parameters := Packet + HciEventHeaderLength;
  Result := True;
end;

function ParseCommandResult(Code: Byte; Parameters: PByte; ParameterLength: LongWord;
  out CommandResult: TCommandResult): Boolean;
begin
  ZeroMemory(@CommandResult, SizeOf(CommandResult));
  Result := False;
  if Code = EventCommandComplete then
  begin
    if ParameterLength < 3 then
      Exit;
    CommandResult.IsStatus := False;
    CommandResult.Credits := Parameters[0];
    CommandResult.Opcode := ReadWordAt(Parameters + 1);
    CommandResult.Parameters := Parameters + 3;
    CommandResult.ParameterLength := ParameterLength - 3;
    { A command without return parameters (a NOP's credits) has no
      status; it counts as success. }
    if CommandResult.ParameterLength > 0 then
      CommandResult.Status := CommandResult.Parameters[0];
    Result := True;
  end
  else if Code = EventCommandStatus then
  begin
    if ParameterLength < 4 then
      Exit;
    CommandResult.IsStatus := True;
    CommandResult.Status := Parameters[0];
    CommandResult.Credits := Parameters[1];
    CommandResult.Opcode := ReadWordAt(Parameters + 2);
    CommandResult.Parameters := Parameters;
    CommandResult.ParameterLength := 1;
    Result := True;
  end;
end;

procedure WriteAclHeader(Buffer: PByte; Handle: Word; Boundary: Byte; Length: Word);
begin
  WriteWordAt(Buffer, (Handle and $0FFF) or (Word(Boundary and 3) shl 12));
  WriteWordAt(Buffer + 2, Length);
end;

function ParseAclHeader(Packet: PByte; Length: LongWord; out Header: TAclHeader): Boolean;
var
  First: Word;
begin
  ZeroMemory(@Header, SizeOf(Header));
  if Length < HciAclHeaderLength then
    Exit(False);
  First := ReadWordAt(Packet);
  Header.Handle := First and $0FFF;
  Header.Boundary := (First shr 12) and 3;
  Header.Broadcast := (First shr 14) and 3;
  Header.Length := ReadWordAt(Packet + 2);
  Result := HciAclHeaderLength + Header.Length <= Length;
end;

function OpcodeGroup(Opcode: Word): Word;
begin
  Result := Opcode shr 10;
end;

function OpcodeCommand(Opcode: Word): Word;
begin
  Result := Opcode and $03FF;
end;

end.
