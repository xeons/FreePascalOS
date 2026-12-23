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
  The Goodix match-on-chip protocol (the Framework 16's reader, 27c6:609c,
  and its kin; libfprint's goodixmoc read for behaviour, nothing
  translated). The reader matches on its own chip: the host never sees
  a print, only template ids.

  A package is an 8-byte header (command 0 and 1, a package number, a
  sequence number, the length of the body and its CRC-32 little-endian,
  a CRC-8 of the first six bytes and its complement), the body, and a
  CRC-32 (the common reflected one, of the header and the body). The
  reader answers a command with an acknowledgement (command 0 AAh: a
  result byte and the command acknowledged), then, for most commands,
  a package of the command's own with its answer.

  A template id ("finger id") the host gives the reader: the length (2
  bytes, little-endian), 43h, 1, the finger index, 0, 32 bytes of
  account id (zeros), the template id the reader made (32 bytes), the
  user id's length, the user id, 0.
}
unit Goodix.Protocol;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  GoodixHeaderBytes = 8;
  GoodixCrcBytes = 4;
  GoodixTemplateIdBytes = 32;
  GoodixMaximumFingers = 20;
  { The longest user id the reader keeps with a template. }
  GoodixUserIdBytes = 56;

  GoodixSuccess = $00;
  GoodixFailed = $80;
  GoodixFingerIdMissing = $9C;
  GoodixTemplateIncomplete = $B8;
  GoodixWaitFingerUpTimeout = $C7;
  GoodixNoSpace = $8F;

  GoodixAcknowledge = $AA;
  GoodixEnroll = $A0;
  GoodixEnrollStart = $A1;
  GoodixCapture = $A2;
  GoodixCheckDuplicate = $A3;
  GoodixCommitEnrollment = $A4;
  GoodixIdentify = $A5;
  GoodixFingerList = $A6;
  GoodixDeleteTemplate = $A7;
  GoodixGetVersion = $D0;
  GoodixUpdateConfiguration = $C0;
  GoodixFingerMode = $B0;
  GoodixPowerButtonShield = $E0;

  GoodixDefault = $00;
  GoodixDeleteOne = $04;
  GoodixDeleteAll = $01;
  GoodixWriteConfigurationToFlash = $01;
  GoodixSetFingerUp = $02;
  GoodixShieldOff = $00;
  GoodixShieldOn = $01;

  GoodixConfigurationBytes = 128;

type
  TGoodixHeader = record
    Command0, Command1: Byte;
    PackageNumber, Sequence: Byte;
    { The body's length (without the CRC-32). }
    BodyLength: Word;
    Crc8, InvertedCrc8: Byte;
  end;

  TGoodixTemplate = record
    FingerIndex: Byte;
    TemplateId: TBytes;
    UserId: string;
  end;

  TGoodixResponse = record
    Command0, Command1: Byte;
    Result: Byte;
    AcknowledgedCommand: Byte;
    MaximumPrints: Byte;
    FirmwareType, FirmwareVersion, Sensor: string;
    Quality, Coverage: Byte;
    TemplateId: TBytes;
    Rollback: Boolean;
    Overlay, PreOverlay: Byte;
    Duplicate: Boolean;
    Match: Boolean;
    Templates: array of TGoodixTemplate;
  end;

  { Takes packages out of what bulk IN brings, which may cut a package
    or carry more than one. }
  TGoodixAssembler = class
  private
    FPending: TBytes;
  public
    procedure Add(const Data: TBytes);
    { The next whole package; False until one is there. Bad is set for
      a package whose CRC-32 is wrong (it is dropped). }
    function Take(out Package: TBytes; out Bad: Boolean): Boolean;
    procedure Clear;
  end;

function GoodixCrc8(const Data; Count: LongInt): Byte;
function GoodixCrc32(const Data; Count: LongInt): LongWord;
function BuildGoodixPackage(Command0, Command1, Sequence: Byte; const Payload: TBytes): TBytes;
{ The header of Package and its body; False if Package is too short or
  its CRC-32 is wrong. }
function ParseGoodixPackage(const Package: TBytes; out Header: TGoodixHeader; out Body: TBytes): Boolean;
{ The answer in Body to the command Header names; False if it is cut
  short. }
function ParseGoodixResponse(const Header: TGoodixHeader; const Body: TBytes; out Response: TGoodixResponse): Boolean;
function EncodeFingerId(const TemplateId: TBytes; const UserId: string): TBytes;
{ The sensor configuration written to the reader at the start (its
  values as the reader's maker gives them), with its CRC-32. }
function GoodixSensorConfiguration: TBytes;
function GoodixConfigurationValue(Index: LongInt): Byte;

implementation

const
  SensorConfiguration: array[0..25] of Byte = (
    $00, $00, $64, $50, $0F, $41, $08, $0A, $18, $00, $00, $23, $00,
    $00, $01, $01, $00, $01, $01, $01, $01, $00, $01, $01, $05, $05);
  VersionFieldBytes = 8;
  VersionInfoBytes = 2 + 9 * VersionFieldBytes + 38;
  TemplateMarker = $43;

var
  Crc32Table: array[0..255] of LongWord;

procedure MakeCrc32Table;
var
  Index, Bit: LongInt;
  Value: LongWord;
begin
  for Index := 0 to 255 do
  begin
    Value := LongWord(Index);
    for Bit := 1 to 8 do
      if Odd(Value) then
        Value := (Value shr 1) xor $EDB88320
      else
        Value := Value shr 1;
    Crc32Table[Index] := Value;
  end;
end;

function GoodixCrc8(const Data; Count: LongInt): Byte;
var
  Bytes: PByte;
  Crc: LongWord;
  Index, Bit: LongInt;
begin
  Bytes := @Data;
  Crc := 0;
  for Index := 0 to Count - 1 do
  begin
    Crc := Crc xor (LongWord(Bytes[Index]) shl 8);
    for Bit := 1 to 8 do
    begin
      if (Crc and $8000) <> 0 then
        Crc := Crc xor ($1070 shl 3);
      Crc := (Crc shl 1) and $FFFF;
    end;
  end;
  Result := Byte(not (Crc shr 8));
end;

function GoodixCrc32(const Data; Count: LongInt): LongWord;
var
  Bytes: PByte;
  Index: LongInt;
begin
  Bytes := @Data;
  Result := $FFFFFFFF;
  for Index := 0 to Count - 1 do
    Result := Crc32Table[Byte(Result xor Bytes[Index])] xor (Result shr 8);
  Result := not Result;
end;

procedure PutLongWord(var Data: TBytes; Offset: LongInt; Value: LongWord);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Data[Offset + 2] := Byte(Value shr 16);
  Data[Offset + 3] := Byte(Value shr 24);
end;

function GetWord(const Data: TBytes; Offset: LongInt): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

function GetLongWord(const Data: TBytes; Offset: LongInt): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function BuildGoodixPackage(Command0, Command1, Sequence: Byte; const Payload: TBytes): TBytes;
var
  Size: LongInt;
begin
  Size := Length(Payload) + GoodixCrcBytes;
  Result := nil;
  SetLength(Result, GoodixHeaderBytes + Length(Payload) + GoodixCrcBytes);
  Result[0] := Command0;
  Result[1] := Command1;
  Result[2] := 0;
  Result[3] := Sequence;
  Result[4] := Byte(Size);
  Result[5] := Byte(Size shr 8);
  Result[6] := GoodixCrc8(Result[0], 6);
  Result[7] := Byte(not Result[6]);
  if Length(Payload) > 0 then
    Move(Payload[0], Result[GoodixHeaderBytes], Length(Payload));
  PutLongWord(Result, GoodixHeaderBytes + Length(Payload), GoodixCrc32(Result[0], GoodixHeaderBytes +
    Length(Payload)));
end;

function ParseGoodixPackage(const Package: TBytes; out Header: TGoodixHeader; out Body: TBytes): Boolean;
var
  Size: LongInt;
begin
  Header := Default(TGoodixHeader);
  Body := nil;
  if Length(Package) < GoodixHeaderBytes + GoodixCrcBytes then
    Exit(False);
  Header.Command0 := Package[0];
  Header.Command1 := Package[1];
  Header.PackageNumber := Package[2];
  Header.Sequence := Package[3];
  Size := GetWord(Package, 4);
  Header.Crc8 := Package[6];
  Header.InvertedCrc8 := Package[7];
  if (Size < GoodixCrcBytes) or (Length(Package) < GoodixHeaderBytes + Size) then
    Exit(False);
  Header.BodyLength := Size - GoodixCrcBytes;
  if GoodixCrc32(Package[0], GoodixHeaderBytes + Header.BodyLength) <>
    GetLongWord(Package, GoodixHeaderBytes + Header.BodyLength) then
    Exit(False);
  Body := Copy(Package, GoodixHeaderBytes, Header.BodyLength);
  Result := True;
end;

function FixedText(const Data: TBytes; Offset, Count: LongInt): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := Offset to Offset + Count - 1 do
  begin
    if Data[Index] = 0 then
      Break;
    Result := Result + Char(Data[Index]);
  end;
end;

{ A template id at Offset, Count bytes of it. }
function ParseFingerId(const Data: TBytes; Offset, Count: LongInt; out Template: TGoodixTemplate): Boolean;
var
  Size, Index: LongInt;
begin
  Template := Default(TGoodixTemplate);
  Result := False;
  if (Count < 4 + 32 + GoodixTemplateIdBytes + 1) or (Offset + Count > Length(Data)) or
    (Data[Offset] <> TemplateMarker) then
    Exit;
  Template.FingerIndex := Data[Offset + 2];
  Template.TemplateId := Copy(Data, Offset + 4 + 32, GoodixTemplateIdBytes);
  Size := Data[Offset + 4 + 32 + GoodixTemplateIdBytes];
  if (Size > GoodixUserIdBytes) or (4 + 32 + GoodixTemplateIdBytes + 1 + Size > Count) then
    Exit;
  Template.UserId := '';
  for Index := 0 to Size - 1 do
  begin
    if Data[Offset + 4 + 32 + GoodixTemplateIdBytes + 1 + Index] = 0 then
      Break;
    Template.UserId := Template.UserId + Char(Data[Offset + 4 + 32 + GoodixTemplateIdBytes + 1 + Index]);
  end;
  Result := True;
end;

function ParseGoodixResponse(const Header: TGoodixHeader; const Body: TBytes; out Response: TGoodixResponse): Boolean;
var
  Offset, Size, Index, Count: LongInt;
  Template: TGoodixTemplate;
begin
  Response := Default(TGoodixResponse);
  Response.Command0 := Header.Command0;
  Response.Command1 := Header.Command1;
  Result := False;
  if Length(Body) < 1 then
    Exit;
  Response.Result := Body[0];
  case Header.Command0 of
    GoodixAcknowledge:
      begin
        if Length(Body) < 2 then
          Exit;
        Response.AcknowledgedCommand := Body[1];
      end;
    GoodixUpdateConfiguration:
      begin
        Response.MaximumPrints := GoodixMaximumFingers;
        if Length(Body) >= 3 then
          Response.MaximumPrints := Body[2];
      end;
    GoodixGetVersion:
      begin
        if Length(Body) < 1 + VersionInfoBytes then
          Exit;
        Response.FirmwareType := FixedText(Body, 1 + 2, VersionFieldBytes);
        Response.FirmwareVersion := FixedText(Body, 1 + 2 + VersionFieldBytes, VersionFieldBytes);
        Response.Sensor := FixedText(Body, 1 + 2 + 4 * VersionFieldBytes, VersionFieldBytes);
      end;
    GoodixCapture:
      if Header.Command1 = GoodixDefault then
      begin
        if Length(Body) < 3 then
          Exit;
        Response.Quality := Body[1];
        Response.Coverage := Body[2];
      end;
    GoodixEnrollStart:
      if Response.Result = GoodixSuccess then
      begin
        if Length(Body) < 1 + GoodixTemplateIdBytes then
          Exit;
        Response.TemplateId := Copy(Body, 1, GoodixTemplateIdBytes);
      end;
    GoodixEnroll:
      begin
        Response.Rollback := Response.Result >= $80;
        if Length(Body) < 3 then
          Exit;
        Response.Overlay := Body[1];
        Response.PreOverlay := Body[2];
      end;
    GoodixCheckDuplicate:
      begin
        Response.Duplicate := Response.Result <> 0;
        if Response.Duplicate then
        begin
          if Length(Body) < 3 then
            Exit;
          Size := GetWord(Body, 1);
          if not ParseFingerId(Body, 3, Size, Template) then
            Exit;
          SetLength(Response.Templates, 1);
          Response.Templates[0] := Template;
        end;
      end;
    GoodixFingerList:
      if Response.Result = GoodixSuccess then
      begin
        if Length(Body) < 2 then
          Exit;
        Count := Body[1];
        if Count > GoodixMaximumFingers then
          Exit;
        Offset := 2;
        for Index := 1 to Count do
        begin
          if Offset + 2 > Length(Body) then
            Exit;
          Size := GetWord(Body, Offset);
          Inc(Offset, 2);
          if not ParseFingerId(Body, Offset, Size, Template) then
            Exit;
          Insert(Template, Response.Templates, Length(Response.Templates));
          Inc(Offset, Size);
        end;
      end;
    GoodixIdentify:
      begin
        Response.Match := Response.Result = 0;
        if Response.Match then
        begin
          { Reject detail (2), score (4), study (1), the id's length. }
          if Length(Body) < 1 + 2 + 4 + 1 + 2 then
            Exit;
          Size := GetWord(Body, 8);
          if ParseFingerId(Body, 10, Size, Template) then
          begin
            SetLength(Response.Templates, 1);
            Response.Templates[0] := Template;
          end
          else
          begin
            Response.Match := False;
            Response.Result := GoodixFailed;
          end;
        end;
      end;
  end;
  Result := True;
end;

function EncodeFingerId(const TemplateId: TBytes; const UserId: string): TBytes;
var
  Size, UserBytes, Offset: LongInt;
begin
  UserBytes := Length(UserId);
  if UserBytes > GoodixUserIdBytes then
    UserBytes := GoodixUserIdBytes;
  Size := 70 + UserBytes;
  Result := nil;
  SetLength(Result, Size + 2);
  FillChar(Result[0], Length(Result), 0);
  Result[0] := Byte(Size);
  Result[1] := Byte(Size shr 8);
  Result[2] := TemplateMarker;
  Result[3] := 1;
  Result[4] := 1;
  Offset := 6 + 32;
  if Length(TemplateId) > 0 then
    if Length(TemplateId) < GoodixTemplateIdBytes then
      Move(TemplateId[0], Result[Offset], Length(TemplateId))
    else
      Move(TemplateId[0], Result[Offset], GoodixTemplateIdBytes);
  Inc(Offset, GoodixTemplateIdBytes);
  Result[Offset] := Byte(UserBytes);
  Inc(Offset);
  if UserBytes > 0 then
    Move(UserId[1], Result[Offset], UserBytes);
end;

function GoodixSensorConfiguration: TBytes;
begin
  Result := nil;
  SetLength(Result, GoodixConfigurationBytes);
  FillChar(Result[0], Length(Result), 0);
  Move(SensorConfiguration[0], Result[0], Length(SensorConfiguration));
  Result[Length(SensorConfiguration)] := 1;
  PutLongWord(Result, GoodixConfigurationBytes - GoodixCrcBytes, GoodixCrc32(Result[0], GoodixConfigurationBytes -
    GoodixCrcBytes));
end;

function GoodixConfigurationValue(Index: LongInt): Byte;
begin
  if (Index >= 0) and (Index <= High(SensorConfiguration)) then
    Result := SensorConfiguration[Index]
  else
    Result := 0;
end;

procedure TGoodixAssembler.Add(const Data: TBytes);
begin
  FPending := Concat(FPending, Data);
end;

function TGoodixAssembler.Take(out Package: TBytes; out Bad: Boolean): Boolean;
var
  Size: LongInt;
  Header: TGoodixHeader;
  Body: TBytes;
begin
  Package := nil;
  Bad := False;
  if Length(FPending) < GoodixHeaderBytes then
    Exit(False);
  { The reader's header CRC-8 is not checked (nor by libfprint): the
    package's CRC-32 is. }
  Size := GetWord(FPending, 4);
  if Length(FPending) < GoodixHeaderBytes + Size then
    Exit(False);
  Package := Copy(FPending, 0, GoodixHeaderBytes + Size);
  Delete(FPending, 0, GoodixHeaderBytes + Size);
  if not ParseGoodixPackage(Package, Header, Body) then
  begin
    Bad := True;
    Package := nil;
  end;
  Result := True;
end;

procedure TGoodixAssembler.Clear;
begin
  FPending := nil;
end;

initialization
  MakeCrc32Table;
end.
