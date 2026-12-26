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
  The Service Discovery Protocol's data (Core volume 3 part B): data
  elements (a type and size byte, then the value, big endian), the
  requests and responses, our own service records and the answers to
  another device's questions about them, and finding a HID device's
  report descriptor in its record.

  Our records: an A2DP source (headphones look for it before they let
  us stream). No state here, so the host tests check it all.
}
unit Bluetooth.SdpElements;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Packets;

const
  SdpErrorResponse = $01;
  SdpServiceSearchRequest = $02;
  SdpServiceSearchResponse = $03;
  SdpServiceAttributeRequest = $04;
  SdpServiceAttributeResponse = $05;
  SdpServiceSearchAttributeRequest = $06;
  SdpServiceSearchAttributeResponse = $07;

  SdpHeaderLength = 5;

  ElementNil = 0;
  ElementUnsigned = 1;
  ElementSigned = 2;
  ElementUuid = 3;
  ElementText = 4;
  ElementBoolean = 5;
  ElementSequence = 6;
  ElementAlternative = 7;
  ElementUrl = 8;

  UuidL2cap = $0100;
  UuidRfcomm = $0003;
  UuidHeadset = $1108;
  UuidHandsFree = $111E;
  UuidHandsFreeGateway = $111F;
  UuidGenericAudio = $1203;
  AttributeProtocolDescriptorList = $0004;
  AttributeSupportedFeatures = $0311;
  UuidAvdtp = $0019;
  UuidAudioSource = $110A;
  UuidAudioSink = $110B;
  UuidAdvancedAudio = $110D;
  UuidHumanInterface = $1124;
  UuidPublicBrowseGroup = $1002;

  AttributeHidDescriptorList = $0206;

type
  TSdpElement = record
    Kind: Byte;
    Data: PByte;
    Length: LongWord;
  end;

{ The next element; False if the rest is cut short. }
function TakeSdpElement(var Reader: TPacketReader; out Element: TSdpElement): Boolean;
{ An unsigned or UUID element's value (16 or 32 bits; a 128-bit UUID of
  the Bluetooth base gives its short form). }
function SdpElementValue(const Element: TSdpElement): LongWord;

{ Sequences with a 16-bit length, patched by EndSdpSequence. }
function BeginSdpSequence(var Writer: TPacketWriter): LongWord;
procedure EndSdpSequence(var Writer: TPacketWriter; Start: LongWord);
procedure PutSdpUuid16(var Writer: TPacketWriter; Uuid: Word);
procedure PutSdpUnsigned8(var Writer: TPacketWriter; Value: Byte);
procedure PutSdpUnsigned16(var Writer: TPacketWriter; Value: Word);
procedure PutSdpUnsigned32(var Writer: TPacketWriter; Value: LongWord);
procedure PutSdpText(var Writer: TPacketWriter; Text: PChar);

{ A Service Search Attribute Request for the records with Uuid, the
  attributes First to Last. }
procedure BuildSdpSearchAttributeRequest(var Writer: TPacketWriter; Transaction, Uuid, First, Last,
  MaximumBytes: Word; Continuation: PByte; ContinuationLength: Byte);
{ Its response: the attribute lists' bytes in this part, and the
  continuation state (length 0: the last part). }
function ParseSdpSearchAttributeResponse(Data: PByte; Length: LongWord; out Transaction: Word;
  out Lists: PByte; out ListsLength: LongWord; out Continuation: PByte; out ContinuationLength: Byte): Boolean;
{ The HID report descriptor in attribute lists (the first record's
  HIDDescriptorList, its first descriptor of type 22h). }
function FindSdpHidDescriptor(Lists: PByte; Length: LongWord; out Descriptor: PByte;
  out DescriptorLength: LongWord): Boolean;
{ True if the attribute lists hold a record (a record was found). }
function SdpListsHaveRecord(Lists: PByte; Length: LongWord): Boolean;

{ The first record's RFCOMM server channel and supported features. }
function FindSdpRfcommChannel(Lists: PByte; Length: LongWord; out Channel: Byte; out Features: Word): Boolean;
{ The value of attribute Id in a record (a sequence of id, value). }
function FindAttribute(const RecordElement: TSdpElement; Id: Word; out Value: TSdpElement): Boolean;

implementation

uses
  Runtime.Memory;

const
  { The base UUID's last 96 bits: 00000000-0000-1000-8000-00805F9B34FB. }
  BaseUuidTail: array[0..11] of Byte = ($00, $00, $10, $00, $80, $00, $00, $80, $5F, $9B, $34, $FB);

function TakeSdpElement(var Reader: TPacketReader; out Element: TSdpElement): Boolean;
var
  Descriptor, SizeIndex: Byte;
  Length: LongWord;
begin
  Result := False;
  Element.Kind := 0;
  Element.Data := nil;
  Element.Length := 0;
  if RemainingBytes(Reader) < 1 then
    Exit;
  Descriptor := TakeByte(Reader);
  Element.Kind := Descriptor shr 3;
  SizeIndex := Descriptor and 7;
  case SizeIndex of
    0: if Element.Kind = ElementNil then Length := 0 else Length := 1;
    1: Length := 2;
    2: Length := 4;
    3: Length := 8;
    4: Length := 16;
    5: Length := TakeByte(Reader);
    6: Length := TakeWordBigEndian(Reader);
  else
    Length := TakeLongWordBigEndian(Reader);
  end;
  if Reader.Failed or (RemainingBytes(Reader) < Length) then
    Exit;
  Element.Data := CurrentPointer(Reader);
  Element.Length := Length;
  SkipBytes(Reader, Length);
  Result := True;
end;

function SdpElementValue(const Element: TSdpElement): LongWord;
begin
  Result := 0;
  case Element.Length of
    1: Result := Element.Data[0];
    2: Result := (LongWord(Element.Data[0]) shl 8) or Element.Data[1];
    4: Result := (LongWord(Element.Data[0]) shl 24) or (LongWord(Element.Data[1]) shl 16) or
         (LongWord(Element.Data[2]) shl 8) or Element.Data[3];
    16:
      if MemoryIsEqual(@Element.Data[4], @BaseUuidTail[0], 12) then
        Result := (LongWord(Element.Data[0]) shl 24) or (LongWord(Element.Data[1]) shl 16) or
          (LongWord(Element.Data[2]) shl 8) or Element.Data[3];
  end;
end;

function BeginSdpSequence(var Writer: TPacketWriter): LongWord;
begin
  PutByte(Writer, (ElementSequence shl 3) or 6);
  Result := Writer.Length;
  PutWord(Writer, 0);
end;

procedure EndSdpSequence(var Writer: TPacketWriter; Start: LongWord);
var
  Length: Word;
begin
  if Writer.Failed then
    Exit;
  Length := Writer.Length - Start - 2;
  Writer.Data[Start] := Length shr 8;
  Writer.Data[Start + 1] := Length and $FF;
end;

procedure PutSdpUuid16(var Writer: TPacketWriter; Uuid: Word);
begin
  PutByte(Writer, (ElementUuid shl 3) or 1);
  PutWordBigEndian(Writer, Uuid);
end;

procedure PutSdpUnsigned8(var Writer: TPacketWriter; Value: Byte);
begin
  PutByte(Writer, (ElementUnsigned shl 3) or 0);
  PutByte(Writer, Value);
end;

procedure PutSdpUnsigned16(var Writer: TPacketWriter; Value: Word);
begin
  PutByte(Writer, (ElementUnsigned shl 3) or 1);
  PutWordBigEndian(Writer, Value);
end;

procedure PutSdpUnsigned32(var Writer: TPacketWriter; Value: LongWord);
begin
  PutByte(Writer, (ElementUnsigned shl 3) or 2);
  PutLongWordBigEndian(Writer, Value);
end;

procedure PutSdpText(var Writer: TPacketWriter; Text: PChar);
var
  Length: Integer;
begin
  Length := 0;
  while Text[Length] <> #0 do
    Inc(Length);
  PutByte(Writer, (ElementText shl 3) or 5);
  PutByte(Writer, Length);
  PutBytes(Writer, PByte(Text), Length);
end;

procedure BuildSdpSearchAttributeRequest(var Writer: TPacketWriter; Transaction, Uuid, First, Last,
  MaximumBytes: Word; Continuation: PByte; ContinuationLength: Byte);
var
  Start, Sequence: LongWord;
begin
  PutByte(Writer, SdpServiceSearchAttributeRequest);
  PutWordBigEndian(Writer, Transaction);
  Start := Writer.Length;
  PutWordBigEndian(Writer, 0);
  Sequence := BeginSdpSequence(Writer);
  PutSdpUuid16(Writer, Uuid);
  EndSdpSequence(Writer, Sequence);
  PutWordBigEndian(Writer, MaximumBytes);
  Sequence := BeginSdpSequence(Writer);
  PutSdpUnsigned32(Writer, (LongWord(First) shl 16) or Last);
  EndSdpSequence(Writer, Sequence);
  PutByte(Writer, ContinuationLength);
  if ContinuationLength > 0 then
    PutBytes(Writer, Continuation, ContinuationLength);
  if not Writer.Failed then
  begin
    Writer.Data[Start] := (Writer.Length - SdpHeaderLength) shr 8;
    Writer.Data[Start + 1] := (Writer.Length - SdpHeaderLength) and $FF;
  end;
end;

function ParseSdpSearchAttributeResponse(Data: PByte; Length: LongWord; out Transaction: Word;
  out Lists: PByte; out ListsLength: LongWord; out Continuation: PByte; out ContinuationLength: Byte): Boolean;
var
  Reader: TPacketReader;
  ParameterLength: Word;
begin
  Result := False;
  Lists := nil;
  ListsLength := 0;
  Continuation := nil;
  ContinuationLength := 0;
  Transaction := 0;
  StartReader(Reader, Data, Length);
  if TakeByte(Reader) <> SdpServiceSearchAttributeResponse then
    Exit;
  Transaction := TakeWordBigEndian(Reader);
  ParameterLength := TakeWordBigEndian(Reader);
  if Reader.Failed or (RemainingBytes(Reader) < ParameterLength) then
    Exit;
  ListsLength := TakeWordBigEndian(Reader);
  if Reader.Failed or (RemainingBytes(Reader) < ListsLength + 1) then
    Exit;
  Lists := CurrentPointer(Reader);
  SkipBytes(Reader, ListsLength);
  ContinuationLength := TakeByte(Reader);
  if ContinuationLength > 16 then
    Exit;
  Continuation := CurrentPointer(Reader);
  SkipBytes(Reader, ContinuationLength);
  Result := not Reader.Failed;
end;

function SdpListsHaveRecord(Lists: PByte; Length: LongWord): Boolean;
var
  Reader, Inner: TPacketReader;
  Outer, RecordElement: TSdpElement;
begin
  Result := False;
  StartReader(Reader, Lists, Length);
  if not TakeSdpElement(Reader, Outer) or (Outer.Kind <> ElementSequence) then
    Exit;
  StartReader(Inner, Outer.Data, Outer.Length);
  Result := TakeSdpElement(Inner, RecordElement) and (RecordElement.Kind = ElementSequence);
end;

{ The value of attribute Id in a record (a sequence of id, value). }
function FindAttribute(const RecordElement: TSdpElement; Id: Word; out Value: TSdpElement): Boolean;
var
  Reader: TPacketReader;
  IdElement: TSdpElement;
begin
  Result := False;
  StartReader(Reader, RecordElement.Data, RecordElement.Length);
  while TakeSdpElement(Reader, IdElement) do
  begin
    if not TakeSdpElement(Reader, Value) then
      Exit;
    if (IdElement.Kind = ElementUnsigned) and (SdpElementValue(IdElement) = Id) then
      Exit(True);
  end;
end;

function FindSdpHidDescriptor(Lists: PByte; Length: LongWord; out Descriptor: PByte;
  out DescriptorLength: LongWord): Boolean;
var
  Reader, Records, List, Pair: TPacketReader;
  Outer, RecordElement, Value, Entry, TypeElement, Bytes: TSdpElement;
begin
  Result := False;
  Descriptor := nil;
  DescriptorLength := 0;
  StartReader(Reader, Lists, Length);
  if not TakeSdpElement(Reader, Outer) or (Outer.Kind <> ElementSequence) then
    Exit;
  StartReader(Records, Outer.Data, Outer.Length);
  while TakeSdpElement(Records, RecordElement) do
  begin
    if (RecordElement.Kind <> ElementSequence) or
       not FindAttribute(RecordElement, AttributeHidDescriptorList, Value) or (Value.Kind <> ElementSequence) then
      Continue;
    StartReader(List, Value.Data, Value.Length);
    while TakeSdpElement(List, Entry) do
    begin
      if Entry.Kind <> ElementSequence then
        Continue;
      StartReader(Pair, Entry.Data, Entry.Length);
      if TakeSdpElement(Pair, TypeElement) and TakeSdpElement(Pair, Bytes) and
         (SdpElementValue(TypeElement) = $22) and (Bytes.Kind in [ElementText, ElementUrl]) and (Bytes.Length > 0) then
      begin
        Descriptor := Bytes.Data;
        DescriptorLength := Bytes.Length;
        Exit(True);
      end;
    end;
  end;
end;

{ The first record's RFCOMM server channel (in its protocol descriptor
  list) and supported features (0 if it has none). }
function FindSdpRfcommChannel(Lists: PByte; Length: LongWord; out Channel: Byte; out Features: Word): Boolean;
var
  Reader, Records, List, Protocol: TPacketReader;
  Outer, RecordElement, Value, Entry, UuidElement, Parameter: TSdpElement;
begin
  Result := False;
  Channel := 0;
  Features := 0;
  StartReader(Reader, Lists, Length);
  if not TakeSdpElement(Reader, Outer) or (Outer.Kind <> ElementSequence) then
    Exit;
  StartReader(Records, Outer.Data, Outer.Length);
  if not TakeSdpElement(Records, RecordElement) or (RecordElement.Kind <> ElementSequence) then
    Exit;
  if FindAttribute(RecordElement, AttributeSupportedFeatures, Value) and (Value.Kind = ElementUnsigned) then
    Features := SdpElementValue(Value);
  if not FindAttribute(RecordElement, AttributeProtocolDescriptorList, Value) or (Value.Kind <> ElementSequence) then
    Exit;
  StartReader(List, Value.Data, Value.Length);
  while TakeSdpElement(List, Entry) do
  begin
    if Entry.Kind <> ElementSequence then
      Continue;
    StartReader(Protocol, Entry.Data, Entry.Length);
    if TakeSdpElement(Protocol, UuidElement) and (UuidElement.Kind = ElementUuid) and
       (SdpElementValue(UuidElement) = UuidRfcomm) and TakeSdpElement(Protocol, Parameter) and
       (Parameter.Kind = ElementUnsigned) then
    begin
      Channel := SdpElementValue(Parameter);
      Exit(Channel <> 0);
    end;
  end;
end;

end.
