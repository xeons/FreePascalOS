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

{ Answers a request to our SDP server; the response's length. }
function AnswerSdpRequest(Request: PByte; Length: LongWord; Response: PByte; Capacity: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

const
  { The base UUID's last 96 bits: 00000000-0000-1000-8000-00805F9B34FB. }
  BaseUuidTail: array[0..11] of Byte = ($00, $00, $10, $00, $80, $00, $00, $80, $5F, $9B, $34, $FB);
  SourceRecordHandle = $00010001;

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

{ --- Our server ------------------------------------------------------------------ }

procedure PutProtocol(var Writer: TPacketWriter; Uuid, Parameter: Word);
var
  Sequence: LongWord;
begin
  Sequence := BeginSdpSequence(Writer);
  PutSdpUuid16(Writer, Uuid);
  PutSdpUnsigned16(Writer, Parameter);
  EndSdpSequence(Writer, Sequence);
end;

{ The attributes of our A2DP source record within the ranges of
  AttributeIds (an SDP sequence of 16-bit ids and 32-bit ranges), as a
  sequence of id, value. }
function WantsAttribute(AttributeIds: PByte; Length: LongWord; Id: Word): Boolean;
var
  Reader: TPacketReader;
  Element: TSdpElement;
  Value: LongWord;
begin
  Result := False;
  StartReader(Reader, AttributeIds, Length);
  while TakeSdpElement(Reader, Element) do
  begin
    Value := SdpElementValue(Element);
    if Element.Length = 2 then
    begin
      if Value = Id then
        Exit(True);
    end
    else if Element.Length = 4 then
      if (Id >= Value shr 16) and (Id <= Value and $FFFF) then
        Exit(True);
  end;
end;

procedure PutSourceRecord(var Writer: TPacketWriter; AttributeIds: PByte; IdsLength: LongWord);
var
  RecordStart, Sequence, Inner: LongWord;
begin
  RecordStart := BeginSdpSequence(Writer);
  if WantsAttribute(AttributeIds, IdsLength, $0000) then
  begin
    PutSdpUnsigned16(Writer, $0000);
    PutSdpUnsigned32(Writer, SourceRecordHandle);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0001) then
  begin
    PutSdpUnsigned16(Writer, $0001);
    Sequence := BeginSdpSequence(Writer);
    PutSdpUuid16(Writer, UuidAudioSource);
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0004) then
  begin
    PutSdpUnsigned16(Writer, $0004);
    Sequence := BeginSdpSequence(Writer);
    PutProtocol(Writer, UuidL2cap, $0019);
    PutProtocol(Writer, UuidAvdtp, $0103);
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0005) then
  begin
    PutSdpUnsigned16(Writer, $0005);
    Sequence := BeginSdpSequence(Writer);
    PutSdpUuid16(Writer, UuidPublicBrowseGroup);
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0009) then
  begin
    PutSdpUnsigned16(Writer, $0009);
    Sequence := BeginSdpSequence(Writer);
    Inner := BeginSdpSequence(Writer);
    PutSdpUuid16(Writer, UuidAdvancedAudio);
    PutSdpUnsigned16(Writer, $0103);
    EndSdpSequence(Writer, Inner);
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0100) then
  begin
    PutSdpUnsigned16(Writer, $0100);
    PutSdpText(Writer, 'Audio Source');
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0311) then
  begin
    PutSdpUnsigned16(Writer, $0311);
    PutSdpUnsigned16(Writer, $0001);
  end;
  EndSdpSequence(Writer, RecordStart);
end;

{ True if every UUID of the search pattern is in our source record. }
function PatternMatches(Pattern: PByte; Length: LongWord): Boolean;
var
  Reader: TPacketReader;
  Element: TSdpElement;
  Value: LongWord;
begin
  Result := False;
  StartReader(Reader, Pattern, Length);
  while TakeSdpElement(Reader, Element) do
  begin
    if Element.Kind <> ElementUuid then
      Exit(False);
    Value := SdpElementValue(Element);
    if not ((Value = UuidAudioSource) or (Value = UuidL2cap) or (Value = UuidAvdtp) or
       (Value = UuidAdvancedAudio) or (Value = UuidPublicBrowseGroup)) then
      Exit(False);
    Result := True;
  end;
end;

procedure PutHeader(var Writer: TPacketWriter; PduId: Byte; Transaction: Word);
begin
  PutByte(Writer, PduId);
  PutWordBigEndian(Writer, Transaction);
  PutWordBigEndian(Writer, 0);
end;

procedure PatchParameterLength(var Writer: TPacketWriter);
begin
  if Writer.Failed then
    Exit;
  Writer.Data[3] := (Writer.Length - SdpHeaderLength) shr 8;
  Writer.Data[4] := (Writer.Length - SdpHeaderLength) and $FF;
end;

function AnswerError(Response: PByte; Capacity: LongWord; Transaction, Code: Word): LongWord;
var
  Writer: TPacketWriter;
begin
  StartWriter(Writer, Response, Capacity);
  PutHeader(Writer, SdpErrorResponse, Transaction);
  PutWordBigEndian(Writer, Code);
  PatchParameterLength(Writer);
  Result := Writer.Length;
end;

{ The attribute bytes from Offset on, at most Maximum, with a
  continuation state (the offset) if more follow. }
procedure PutPart(var Writer: TPacketWriter; Lists: PByte; ListsLength, Offset, Maximum: LongWord);
var
  Part: LongWord;
begin
  if Offset > ListsLength then
    Offset := ListsLength;
  Part := ListsLength - Offset;
  if Part > Maximum then
    Part := Maximum;
  PutWordBigEndian(Writer, Part);
  PutBytes(Writer, Lists + Offset, Part);
  if Offset + Part < ListsLength then
  begin
    PutByte(Writer, 2);
    PutWordBigEndian(Writer, Offset + Part);
  end
  else
    PutByte(Writer, 0);
end;

function AnswerSdpRequest(Request: PByte; Length: LongWord; Response: PByte; Capacity: LongWord): LongWord;
var
  Reader: TPacketReader;
  PduId: Byte;
  Transaction, ParameterLength, Maximum, Offset: Word;
  Pattern, AttributeIds: TSdpElement;
  Handle: LongWord;
  Writer, Lists: TPacketWriter;
  ListsBuffer: array[0..255] of Byte;
  Matches: Boolean;
  ContinuationLength: Byte;
  Sequence: LongWord;
begin
  StartReader(Reader, Request, Length);
  PduId := TakeByte(Reader);
  Transaction := TakeWordBigEndian(Reader);
  ParameterLength := TakeWordBigEndian(Reader);
  if Reader.Failed or (RemainingBytes(Reader) < ParameterLength) then
    Exit(AnswerError(Response, Capacity, Transaction, $0004));
  StartWriter(Writer, Response, Capacity);
  case PduId of
    SdpServiceSearchRequest:
      begin
        if not TakeSdpElement(Reader, Pattern) then
          Exit(AnswerError(Response, Capacity, Transaction, $0003));
        Matches := PatternMatches(Pattern.Data, Pattern.Length);
        PutHeader(Writer, SdpServiceSearchResponse, Transaction);
        PutWordBigEndian(Writer, Ord(Matches));
        PutWordBigEndian(Writer, Ord(Matches));
        if Matches then
          PutLongWordBigEndian(Writer, SourceRecordHandle);
        PutByte(Writer, 0);
      end;
    SdpServiceAttributeRequest, SdpServiceSearchAttributeRequest:
      begin
        Matches := True;
        if PduId = SdpServiceAttributeRequest then
        begin
          Handle := TakeLongWordBigEndian(Reader);
          Matches := Handle = SourceRecordHandle;
          if not Matches then
            Exit(AnswerError(Response, Capacity, Transaction, $0002));
        end
        else
        begin
          if not TakeSdpElement(Reader, Pattern) then
            Exit(AnswerError(Response, Capacity, Transaction, $0003));
          Matches := PatternMatches(Pattern.Data, Pattern.Length);
        end;
        Maximum := TakeWordBigEndian(Reader);
        if not TakeSdpElement(Reader, AttributeIds) or (Maximum < 7) then
          Exit(AnswerError(Response, Capacity, Transaction, $0003));
        ContinuationLength := TakeByte(Reader);
        Offset := 0;
        if ContinuationLength = 2 then
          Offset := TakeWordBigEndian(Reader);
        StartWriter(Lists, @ListsBuffer[0], SizeOf(ListsBuffer));
        if PduId = SdpServiceAttributeRequest then
          PutSourceRecord(Lists, AttributeIds.Data, AttributeIds.Length)
        else
        begin
          Sequence := BeginSdpSequence(Lists);
          if Matches then
            PutSourceRecord(Lists, AttributeIds.Data, AttributeIds.Length);
          EndSdpSequence(Lists, Sequence);
        end;
        if PduId = SdpServiceAttributeRequest then
          PutHeader(Writer, SdpServiceAttributeResponse, Transaction)
        else
          PutHeader(Writer, SdpServiceSearchAttributeResponse, Transaction);
        PutPart(Writer, @ListsBuffer[0], Lists.Length, Offset, Maximum);
      end;
  else
    Exit(AnswerError(Response, Capacity, Transaction, $0003));
  end;
  PatchParameterLength(Writer);
  if Writer.Failed then
    Exit(AnswerError(Response, Capacity, Transaction, $0004));
  Result := Writer.Length;
end;

end.
