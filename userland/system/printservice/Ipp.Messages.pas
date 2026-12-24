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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  IPP messages (RFC 8010, the encoding; RFC 8011, the model): a request
  or response is the version (2.0 here, 1.1 understood), the operation
  or status code, the request id, attribute groups (operation, job,
  printer, unsupported...) of attributes, each a name and one or more
  values with their value tags, then the end tag and the document's
  data. Collections (begCollection ... endCollection with
  memberAttrName) are kept as their raw values in order, readable
  with CollectionMember.

  Values are kept as their bytes with their tag; the helpers read and
  write integers, enums, booleans, strings, resolutions and ranges.
}
unit Ipp.Messages;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes;

const
  IppTagOperation = $01;
  IppTagJob = $02;
  IppTagEnd = $03;
  IppTagPrinter = $04;
  IppTagUnsupportedGroup = $05;
  IppTagSubscription = $06;
  IppTagEventNotification = $07;
  IppTagDocument = $09;

  IppTagUnsupportedValue = $10;
  IppTagUnknown = $12;
  IppTagNoValue = $13;
  IppTagInteger = $21;
  IppTagBoolean = $22;
  IppTagEnum = $23;
  IppTagOctetString = $30;
  IppTagDateTime = $31;
  IppTagResolution = $32;
  IppTagRange = $33;
  IppTagBeginCollection = $34;
  IppTagTextWithLanguage = $35;
  IppTagNameWithLanguage = $36;
  IppTagEndCollection = $37;
  IppTagText = $41;
  IppTagName = $42;
  IppTagKeyword = $44;
  IppTagUri = $45;
  IppTagUriScheme = $46;
  IppTagCharset = $47;
  IppTagLanguage = $48;
  IppTagMimeType = $49;
  IppTagMemberName = $4A;

  IppPrintJob = $0002;
  IppValidateJob = $0004;
  IppCreateJob = $0005;
  IppSendDocument = $0006;
  IppCancelJob = $0008;
  IppGetJobAttributes = $0009;
  IppGetJobs = $000A;
  IppGetPrinterAttributes = $000B;

  IppStatusOk = $0000;
  IppStatusOkIgnoredOrSubstituted = $0001;
  IppStatusOkConflicting = $0002;
  IppStatusClientBadRequest = $0400;
  IppStatusClientNotPossible = $0404;
  IppStatusClientDocumentFormatNotSupported = $040A;
  IppStatusServerBusy = $0507;

  IppJobPending = 3;
  IppJobHeld = 4;
  IppJobProcessing = 5;
  IppJobStopped = 6;
  IppJobCanceled = 7;
  IppJobAborted = 8;
  IppJobCompleted = 9;

  IppPrinterIdle = 3;
  IppPrinterProcessing = 4;
  IppPrinterStopped = 5;

type
  EIppMessage = class(Exception);

  TIppValue = record
    Tag: Byte;
    Data: TBytes;
  end;

  TIppAttribute = class
  public
    Group: Byte;
    Name: string;
    Values: array of TIppValue;
    procedure Add(Tag: Byte; const Data: TBytes);
    function Count: LongInt;
    { The first value as an integer (integer, enum: 4 bytes), a boolean,
      text (any string tag). }
    function AsInteger(Index: LongInt = 0): LongInt;
    function AsBoolean(Index: LongInt = 0): Boolean;
    function AsText(Index: LongInt = 0): string;
    function HasText(const Text: string): Boolean;
    { All values as text, joined by Separator. }
    function Texts(const Separator: string = ','): string;
  end;

  TIppMessage = class
  private
    FAttributes: TList;
    function GetAttribute(Index: LongInt): TIppAttribute;
  public
    VersionMajor, VersionMinor: Byte;
    { The operation (a request) or status (a response). }
    Code: Word;
    RequestId: LongWord;
    Data: TBytes;
    constructor Create(ACode: Word; ARequestId: LongWord);
    destructor Destroy; override;
    function Add(Group: Byte; const Name: string; Tag: Byte; const Value: TBytes): TIppAttribute;
    function AddText(Group: Byte; const Name: string; Tag: Byte; const Value: string): TIppAttribute;
    function AddInteger(Group: Byte; const Name: string; Tag: Byte; Value: LongInt): TIppAttribute;
    function AddBoolean(Group: Byte; const Name: string; Value: Boolean): TIppAttribute;
    { The attribute Name in Group (0: any group), nil if none. }
    function Find(const Name: string; Group: Byte = 0): TIppAttribute;
    function Count: LongInt;
    property Attributes[Index: LongInt]: TIppAttribute read GetAttribute; default;
    function Encode: TBytes;
    { Raises EIppMessage on a malformed message. }
    class function Decode(const Bytes: TBytes): TIppMessage;
    { The request's standard first attributes: attributes-charset,
      attributes-natural-language, printer-uri (and requesting-user-name
      when given). }
    procedure AddRequestHeader(const PrinterUri, UserName: string);
  end;

function IppText(const Text: string): TBytes;
function IppInteger(Value: LongInt): TBytes;
function IppResolution(CrossFeed, Feed: LongInt; Units: Byte): TBytes;
function IppRange(Lower, Upper: LongInt): TBytes;
function IppStatusText(Status: Word): string;
function IppJobStateText(State: LongInt): string;
function IppOperationName(Operation: Word): string;

implementation

function IppText(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

function IppInteger(Value: LongInt): TBytes;
begin
  Result := nil;
  SetLength(Result, 4);
  Result[0] := Byte(LongWord(Value) shr 24);
  Result[1] := Byte(LongWord(Value) shr 16);
  Result[2] := Byte(LongWord(Value) shr 8);
  Result[3] := Byte(Value);
end;

function IppResolution(CrossFeed, Feed: LongInt; Units: Byte): TBytes;
begin
  Result := Concat(IppInteger(CrossFeed), IppInteger(Feed), [Units]);
end;

function IppRange(Lower, Upper: LongInt): TBytes;
begin
  Result := Concat(IppInteger(Lower), IppInteger(Upper));
end;

function ReadInteger(const Bytes: TBytes; Offset: LongInt): LongInt;
begin
  Result := LongInt((LongWord(Bytes[Offset]) shl 24) or (LongWord(Bytes[Offset + 1]) shl 16) or
    (LongWord(Bytes[Offset + 2]) shl 8) or LongWord(Bytes[Offset + 3]));
end;

procedure TIppAttribute.Add(Tag: Byte; const Data: TBytes);
var
  Value: TIppValue;
begin
  Value.Tag := Tag;
  Value.Data := Data;
  Insert(Value, Values, Length(Values));
end;

function TIppAttribute.Count: LongInt;
begin
  Result := Length(Values);
end;

function TIppAttribute.AsInteger(Index: LongInt): LongInt;
begin
  Result := 0;
  if (Index < Length(Values)) and (Length(Values[Index].Data) >= 4) then
    Result := ReadInteger(Values[Index].Data, 0);
end;

function TIppAttribute.AsBoolean(Index: LongInt): Boolean;
begin
  Result := (Index < Length(Values)) and (Length(Values[Index].Data) >= 1) and (Values[Index].Data[0] <> 0);
end;

function TIppAttribute.AsText(Index: LongInt): string;
var
  Data: TBytes;
  Skip: LongInt;
begin
  Result := '';
  if Index >= Length(Values) then
    Exit;
  Data := Values[Index].Data;
  case Values[Index].Tag of
    IppTagInteger, IppTagEnum:
      Exit(IntToStr(AsInteger(Index)));
    IppTagBoolean:
      if AsBoolean(Index) then
        Exit('true')
      else
        Exit('false');
    IppTagResolution:
      if Length(Data) >= 9 then
      begin
        Result := Format('%dx%d', [ReadInteger(Data, 0), ReadInteger(Data, 4)]);
        if Data[8] = 3 then
          Result := Result + 'dpi'
        else
          Result := Result + 'dpcm';
        Exit;
      end;
    IppTagRange:
      if Length(Data) >= 8 then
        Exit(Format('%d-%d', [ReadInteger(Data, 0), ReadInteger(Data, 4)]));
    IppTagTextWithLanguage, IppTagNameWithLanguage:
      if Length(Data) >= 2 then
      begin
        { The language (2-byte length), then the text (2-byte length). }
        Skip := 2 + ((Data[0] shl 8) or Data[1]);
        if Length(Data) >= Skip + 2 then
          Data := Copy(Data, Skip + 2, MaxInt);
      end;
  end;
  SetLength(Result, Length(Data));
  if Length(Data) > 0 then
    Move(Data[0], Result[1], Length(Data));
end;

function TIppAttribute.HasText(const Text: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Values) do
    if AsText(Index) = Text then
      Exit(True);
  Result := False;
end;

function TIppAttribute.Texts(const Separator: string): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Values) do
  begin
    if Index > 0 then
      Result := Result + Separator;
    Result := Result + AsText(Index);
  end;
end;

constructor TIppMessage.Create(ACode: Word; ARequestId: LongWord);
begin
  inherited Create;
  FAttributes := TList.Create;
  VersionMajor := 2;
  VersionMinor := 0;
  Code := ACode;
  RequestId := ARequestId;
end;

destructor TIppMessage.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FAttributes.Count - 1 do
    TIppAttribute(FAttributes[Index]).Free;
  FAttributes.Free;
  inherited Destroy;
end;

function TIppMessage.GetAttribute(Index: LongInt): TIppAttribute;
begin
  Result := TIppAttribute(FAttributes[Index]);
end;

function TIppMessage.Count: LongInt;
begin
  Result := FAttributes.Count;
end;

function TIppMessage.Add(Group: Byte; const Name: string; Tag: Byte; const Value: TBytes): TIppAttribute;
begin
  Result := TIppAttribute.Create;
  Result.Group := Group;
  Result.Name := Name;
  Result.Add(Tag, Value);
  FAttributes.Add(Result);
end;

function TIppMessage.AddText(Group: Byte; const Name: string; Tag: Byte; const Value: string): TIppAttribute;
begin
  Result := Add(Group, Name, Tag, IppText(Value));
end;

function TIppMessage.AddInteger(Group: Byte; const Name: string; Tag: Byte; Value: LongInt): TIppAttribute;
begin
  Result := Add(Group, Name, Tag, IppInteger(Value));
end;

function TIppMessage.AddBoolean(Group: Byte; const Name: string; Value: Boolean): TIppAttribute;
begin
  Result := Add(Group, Name, IppTagBoolean, TBytes.Create(Ord(Value)));
end;

function TIppMessage.Find(const Name: string; Group: Byte): TIppAttribute;
var
  Index: LongInt;
begin
  for Index := 0 to FAttributes.Count - 1 do
  begin
    Result := TIppAttribute(FAttributes[Index]);
    if (Result.Name = Name) and ((Group = 0) or (Result.Group = Group)) then
      Exit;
  end;
  Result := nil;
end;

procedure TIppMessage.AddRequestHeader(const PrinterUri, UserName: string);
begin
  AddText(IppTagOperation, 'attributes-charset', IppTagCharset, 'utf-8');
  AddText(IppTagOperation, 'attributes-natural-language', IppTagLanguage, 'en');
  AddText(IppTagOperation, 'printer-uri', IppTagUri, PrinterUri);
  if UserName <> '' then
    AddText(IppTagOperation, 'requesting-user-name', IppTagName, UserName);
end;

function TIppMessage.Encode: TBytes;
var
  Stream: TBytesStream;
  Index, ValueIndex: LongInt;
  Attribute: TIppAttribute;
  Group: Byte;

  procedure PutByte(Value: Byte);
  begin
    Stream.WriteByte(Value);
  end;

  procedure PutWord(Value: Word);
  begin
    PutByte(Byte(Value shr 8));
    PutByte(Byte(Value));
  end;

  procedure PutBytes(const Bytes: TBytes);
  begin
    if Length(Bytes) > 0 then
      Stream.WriteBuffer(Bytes[0], Length(Bytes));
  end;

begin
  Stream := TBytesStream.Create(nil);
  try
    PutByte(VersionMajor);
    PutByte(VersionMinor);
    PutWord(Code);
    PutByte(Byte(RequestId shr 24));
    PutByte(Byte(RequestId shr 16));
    PutByte(Byte(RequestId shr 8));
    PutByte(Byte(RequestId));
    Group := 0;
    for Index := 0 to FAttributes.Count - 1 do
    begin
      Attribute := TIppAttribute(FAttributes[Index]);
      if Attribute.Group <> Group then
      begin
        Group := Attribute.Group;
        PutByte(Group);
      end;
      for ValueIndex := 0 to High(Attribute.Values) do
      begin
        PutByte(Attribute.Values[ValueIndex].Tag);
        { The name on the first value only (later ones: additional
          values, a zero-length name). }
        if ValueIndex = 0 then
        begin
          PutWord(Length(Attribute.Name));
          PutBytes(IppText(Attribute.Name));
        end
        else
          PutWord(0);
        PutWord(Length(Attribute.Values[ValueIndex].Data));
        PutBytes(Attribute.Values[ValueIndex].Data);
      end;
    end;
    PutByte(IppTagEnd);
    PutBytes(Data);
    Result := Copy(Stream.Bytes, 0, Stream.Size);
  finally
    Stream.Free;
  end;
end;

class function TIppMessage.Decode(const Bytes: TBytes): TIppMessage;
var
  Offset: LongInt;
  Group, Tag: Byte;
  NameLength, ValueLength: LongInt;
  Name: string;
  Value: TBytes;
  Current: TIppAttribute;
  Depth: LongInt;

  function TakeWord: LongInt;
  begin
    if Offset + 2 > Length(Bytes) then
      raise EIppMessage.Create('the message ends inside a length');
    Result := (Bytes[Offset] shl 8) or Bytes[Offset + 1];
    Inc(Offset, 2);
  end;

begin
  if Length(Bytes) < 9 then
    raise EIppMessage.Create('too short for an IPP message');
  Result := TIppMessage.Create((Bytes[2] shl 8) or Bytes[3], LongWord(ReadInteger(Bytes, 4)));
  try
    Result.VersionMajor := Bytes[0];
    Result.VersionMinor := Bytes[1];
    Offset := 8;
    Group := 0;
    Current := nil;
    Depth := 0;
    repeat
      if Offset >= Length(Bytes) then
        raise EIppMessage.Create('no end-of-attributes tag');
      Tag := Bytes[Offset];
      Inc(Offset);
      if Tag = IppTagEnd then
        Break;
      if Tag < $10 then
      begin
        Group := Tag;
        Current := nil;
        Continue;
      end;
      NameLength := TakeWord;
      if Offset + NameLength > Length(Bytes) then
        raise EIppMessage.Create('a name runs past the message');
      SetLength(Name, NameLength);
      if NameLength > 0 then
        Move(Bytes[Offset], Name[1], NameLength);
      Inc(Offset, NameLength);
      ValueLength := TakeWord;
      if Offset + ValueLength > Length(Bytes) then
        raise EIppMessage.Create('a value runs past the message');
      Value := Copy(Bytes, Offset, ValueLength);
      Inc(Offset, ValueLength);
      { Inside a collection every value (members, their names) belongs
        to the collection's attribute, in order. }
      if Depth > 0 then
      begin
        Current.Add(Tag, Value);
        if Tag = IppTagBeginCollection then
          Inc(Depth)
        else if Tag = IppTagEndCollection then
          Dec(Depth);
        Continue;
      end;
      if NameLength > 0 then
      begin
        Current := TIppAttribute.Create;
        Current.Group := Group;
        Current.Name := Name;
        Result.FAttributes.Add(Current);
      end
      else if Current = nil then
        raise EIppMessage.Create('an additional value without an attribute');
      Current.Add(Tag, Value);
      if Tag = IppTagBeginCollection then
        Depth := 1;
    until False;
    Result.Data := Copy(Bytes, Offset, MaxInt);
  except
    Result.Free;
    raise;
  end;
end;

function IppStatusText(Status: Word): string;
begin
  case Status of
    IppStatusOk: Result := 'successful-ok';
    IppStatusOkIgnoredOrSubstituted: Result := 'successful-ok-ignored-or-substituted-attributes';
    IppStatusOkConflicting: Result := 'successful-ok-conflicting-attributes';
    IppStatusClientBadRequest: Result := 'client-error-bad-request';
    IppStatusClientNotPossible: Result := 'client-error-not-possible';
    IppStatusClientDocumentFormatNotSupported: Result := 'client-error-document-format-not-supported';
    IppStatusServerBusy: Result := 'server-error-busy';
  else
    Result := Format('status %.4xh', [Status]);
  end;
end;

function IppJobStateText(State: LongInt): string;
begin
  case State of
    IppJobPending: Result := 'pending';
    IppJobHeld: Result := 'held';
    IppJobProcessing: Result := 'processing';
    IppJobStopped: Result := 'stopped';
    IppJobCanceled: Result := 'canceled';
    IppJobAborted: Result := 'aborted';
    IppJobCompleted: Result := 'completed';
  else
    Result := 'unknown';
  end;
end;

function IppOperationName(Operation: Word): string;
begin
  case Operation of
    IppPrintJob: Result := 'Print-Job';
    IppValidateJob: Result := 'Validate-Job';
    IppCreateJob: Result := 'Create-Job';
    IppSendDocument: Result := 'Send-Document';
    IppCancelJob: Result := 'Cancel-Job';
    IppGetJobAttributes: Result := 'Get-Job-Attributes';
    IppGetJobs: Result := 'Get-Jobs';
    IppGetPrinterAttributes: Result := 'Get-Printer-Attributes';
  else
    Result := Format('operation %.4xh', [Operation]);
  end;
end;

end.
