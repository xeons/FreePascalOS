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
  Our SDP server's records and its answers: the A2DP source (AVDTP 1.3,
  A2DP 1.3) and the hands-free audio gateway (HFP 1.7 on RFCOMM server
  channel HandsFreeGatewayChannel: service classes 111Fh and 1203h,
  network 0, supported features with wideband speech when the
  controller can), and the AVRCP target (avrcp.c's avrcp_tg_record:
  class 110Ch, L2CAP PSM 23, AVCTP 1.4, AVRCP 1.6, categories 1 to 4
  and player settings, "AVRCP TG"). Service Search, Service Attribute and Service
  Search Attribute requests, with continuation states for answers cut
  to the asker's maximum. Pure.
}
unit Bluetooth.SdpServer;

{$mode objfpc}
{$pointermath on}

interface

const
  SourceRecordHandle = $00010001;
  GatewayRecordHandle = $00010002;
  TargetRecordHandle = $00010003;
  HandsFreeGatewayChannel = 1;
  { The record's SupportedFeatures: wideband speech (HFP 1.7, 5.3). }
  GatewayFeatureWidebandSpeech = $0020;

{ The gateway record's SupportedFeatures. }
procedure SetSdpGatewayFeatures(Features: Word);
{ Answers a request to our SDP server; the response's length. }
function AnswerSdpRequest(Request: PByte; Length: LongWord; Response: PByte; Capacity: LongWord): LongWord;

implementation

uses
  Bluetooth.Packets,
  Bluetooth.SdpElements;

type
  TOurRecord = (RecordSource, RecordGateway, RecordTarget);

const
  UuidAvctp = $0017;
  UuidRemoteTarget = $110C;
  UuidRemoteControl = $110E;
  AvctpPsm = $0017;

var
  GatewayFeatures: Word;

procedure SetSdpGatewayFeatures(Features: Word);
begin
  GatewayFeatures := Features;
end;

function HandleOf(Kind: TOurRecord): LongWord;
begin
  case Kind of
    RecordSource: Result := SourceRecordHandle;
    RecordGateway: Result := GatewayRecordHandle;
  else
    Result := TargetRecordHandle;
  end;
end;

procedure PutProtocol(var Writer: TPacketWriter; Uuid, Parameter: Word);
var
  Sequence: LongWord;
begin
  Sequence := BeginSdpSequence(Writer);
  PutSdpUuid16(Writer, Uuid);
  PutSdpUnsigned16(Writer, Parameter);
  EndSdpSequence(Writer, Sequence);
end;

procedure PutAlone(var Writer: TPacketWriter; Uuid: Word);
var
  Sequence: LongWord;
begin
  Sequence := BeginSdpSequence(Writer);
  PutSdpUuid16(Writer, Uuid);
  EndSdpSequence(Writer, Sequence);
end;

{ Whether attribute Id is within AttributeIds (an SDP sequence of
  16-bit ids and 32-bit ranges). }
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

{ The record's attributes within AttributeIds, as a sequence of id,
  value. }
procedure PutRecord(var Writer: TPacketWriter; Kind: TOurRecord; AttributeIds: PByte; IdsLength: LongWord);
var
  RecordStart, Sequence, Inner: LongWord;
begin
  RecordStart := BeginSdpSequence(Writer);
  if WantsAttribute(AttributeIds, IdsLength, $0000) then
  begin
    PutSdpUnsigned16(Writer, $0000);
    PutSdpUnsigned32(Writer, HandleOf(Kind));
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0001) then
  begin
    PutSdpUnsigned16(Writer, $0001);
    Sequence := BeginSdpSequence(Writer);
    if Kind = RecordSource then
      PutSdpUuid16(Writer, UuidAudioSource)
    else if Kind = RecordTarget then
      PutSdpUuid16(Writer, UuidRemoteTarget)
    else
    begin
      PutSdpUuid16(Writer, UuidHandsFreeGateway);
      PutSdpUuid16(Writer, UuidGenericAudio);
    end;
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0004) then
  begin
    PutSdpUnsigned16(Writer, $0004);
    Sequence := BeginSdpSequence(Writer);
    if Kind = RecordSource then
    begin
      PutProtocol(Writer, UuidL2cap, $0019);
      PutProtocol(Writer, UuidAvdtp, $0103);
    end
    else if Kind = RecordTarget then
    begin
      PutProtocol(Writer, UuidL2cap, AvctpPsm);
      PutProtocol(Writer, UuidAvctp, $0104);
    end
    else
    begin
      PutAlone(Writer, UuidL2cap);
      Inner := BeginSdpSequence(Writer);
      PutSdpUuid16(Writer, UuidRfcomm);
      PutSdpUnsigned8(Writer, HandsFreeGatewayChannel);
      EndSdpSequence(Writer, Inner);
    end;
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0005) then
  begin
    PutSdpUnsigned16(Writer, $0005);
    PutAlone(Writer, UuidPublicBrowseGroup);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0009) then
  begin
    PutSdpUnsigned16(Writer, $0009);
    Sequence := BeginSdpSequence(Writer);
    if Kind = RecordSource then
      PutProtocol(Writer, UuidAdvancedAudio, $0103)
    else if Kind = RecordTarget then
      PutProtocol(Writer, UuidRemoteControl, $0106)
    else
      PutProtocol(Writer, UuidHandsFree, $0107);
    EndSdpSequence(Writer, Sequence);
  end;
  if WantsAttribute(AttributeIds, IdsLength, $0100) then
  begin
    PutSdpUnsigned16(Writer, $0100);
    if Kind = RecordSource then
      PutSdpText(Writer, 'Audio Source')
    else if Kind = RecordTarget then
      PutSdpText(Writer, 'AVRCP TG')
    else
      PutSdpText(Writer, 'Voice Gateway');
  end;
  if (Kind = RecordGateway) and WantsAttribute(AttributeIds, IdsLength, $0301) then
  begin
    { Network: no ability to reject a call (there are none). }
    PutSdpUnsigned16(Writer, $0301);
    PutSdpUnsigned8(Writer, 0);
  end;
  if WantsAttribute(AttributeIds, IdsLength, AttributeSupportedFeatures) then
  begin
    PutSdpUnsigned16(Writer, AttributeSupportedFeatures);
    if Kind = RecordSource then
      PutSdpUnsigned16(Writer, $0001)
    else if Kind = RecordTarget then
      PutSdpUnsigned16(Writer, $0001 or $0002 or $0004 or $0008 or $0010)
    else
      PutSdpUnsigned16(Writer, GatewayFeatures);
  end;
  EndSdpSequence(Writer, RecordStart);
end;

function RecordHasUuid(Kind: TOurRecord; Uuid: LongWord): Boolean;
begin
  if (Uuid = UuidL2cap) or (Uuid = UuidPublicBrowseGroup) then
    Exit(True);
  if Kind = RecordSource then
    Result := (Uuid = UuidAudioSource) or (Uuid = UuidAvdtp) or (Uuid = UuidAdvancedAudio)
  else if Kind = RecordTarget then
    Result := (Uuid = UuidRemoteTarget) or (Uuid = UuidAvctp) or (Uuid = UuidRemoteControl)
  else
    Result := (Uuid = UuidHandsFreeGateway) or (Uuid = UuidGenericAudio) or (Uuid = UuidRfcomm) or
      (Uuid = UuidHandsFree);
end;

{ True if every UUID of the search pattern is in the record. }
function PatternMatches(Kind: TOurRecord; Pattern: PByte; Length: LongWord): Boolean;
var
  Reader: TPacketReader;
  Element: TSdpElement;
begin
  Result := False;
  StartReader(Reader, Pattern, Length);
  while TakeSdpElement(Reader, Element) do
  begin
    if (Element.Kind <> ElementUuid) or not RecordHasUuid(Kind, SdpElementValue(Element)) then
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
  ListsBuffer: array[0..511] of Byte;
  Matches: array[TOurRecord] of Boolean;
  Kind: TOurRecord;
  Count: Word;
  ContinuationLength: Byte;
  Sequence: LongWord;
  Found: Boolean;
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
        Count := 0;
        for Kind := Low(TOurRecord) to High(TOurRecord) do
        begin
          Matches[Kind] := PatternMatches(Kind, Pattern.Data, Pattern.Length);
          if Matches[Kind] then
            Inc(Count);
        end;
        PutHeader(Writer, SdpServiceSearchResponse, Transaction);
        PutWordBigEndian(Writer, Count);
        PutWordBigEndian(Writer, Count);
        for Kind := Low(TOurRecord) to High(TOurRecord) do
          if Matches[Kind] then
            PutLongWordBigEndian(Writer, HandleOf(Kind));
        PutByte(Writer, 0);
      end;
    SdpServiceAttributeRequest, SdpServiceSearchAttributeRequest:
      begin
        Kind := RecordSource;
        if PduId = SdpServiceAttributeRequest then
        begin
          Handle := TakeLongWordBigEndian(Reader);
          Found := False;
          for Kind := Low(TOurRecord) to High(TOurRecord) do
            if HandleOf(Kind) = Handle then
            begin
              Found := True;
              Break;
            end;
          if not Found then
            Exit(AnswerError(Response, Capacity, Transaction, $0002));
        end
        else
        begin
          if not TakeSdpElement(Reader, Pattern) then
            Exit(AnswerError(Response, Capacity, Transaction, $0003));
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
        begin
          PutRecord(Lists, Kind, AttributeIds.Data, AttributeIds.Length);
          PutHeader(Writer, SdpServiceAttributeResponse, Transaction);
        end
        else
        begin
          Sequence := BeginSdpSequence(Lists);
          for Kind := Low(TOurRecord) to High(TOurRecord) do
            if PatternMatches(Kind, Pattern.Data, Pattern.Length) then
              PutRecord(Lists, Kind, AttributeIds.Data, AttributeIds.Length);
          EndSdpSequence(Lists, Sequence);
          PutHeader(Writer, SdpServiceSearchAttributeResponse, Transaction);
        end;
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
