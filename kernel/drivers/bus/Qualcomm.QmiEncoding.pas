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
  The Qualcomm MSM Interface's message encoding (Linux 7.3.7's
  drivers/soc/qcom/qmi_encdec.c and include/linux/soc/qcom/qmi.h,
  GPL-2.0): a message is the QMI header, then TLVs (a type byte and a
  16-bit length) whose values are the fields of a C structure as an
  element table describes them (struct qmi_elem_info: the data type,
  the element count and size, the array kind, the TLV type, the field's
  offset, the nested table). The routines are Linux's, step for step;
  the tables come from Linux's own (QualcommWireless.QmiMessages, made
  by script from ath11k's qmi.c), and the host test encodes and decodes
  every one of them against qmi_encdec.c compiled on the host.
}
unit Qualcomm.QmiEncoding;

{$mode objfpc}
{$pointermath on}

interface

const
  { enum qmi_elem_type. }
  QmiEndOfTable = 0;
  QmiOptionalFlag = 1;
  QmiDataLength = 2;
  QmiUnsigned1Byte = 3;
  QmiUnsigned2Byte = 4;
  QmiUnsigned4Byte = 5;
  QmiUnsigned8Byte = 6;
  QmiSigned2ByteEnum = 7;
  QmiSigned4ByteEnum = 8;
  QmiStructure = 9;
  QmiString = 10;
  { enum qmi_array_type. }
  QmiNoArray = 0;
  QmiStaticArray = 1;
  QmiVariableLengthArray = 2;
  { struct qmi_header's type. }
  QmiRequest = 0;
  QmiResponse = 2;
  QmiIndication = 4;
  QmiCommonTlvType = 0;
  QmiResultSuccess = 0;
  QmiResultFailure = 1;
  QmiErrorNone = 0;
  QmiErrorMalformedMessage = 1;
  QmiErrorNoMemory = 2;
  QmiErrorInternal = 3;
  QmiErrorClientIdsExhausted = 5;
  QmiErrorInvalidId = 41;
  QmiErrorEncoding = 58;
  QmiErrorDisabled = 69;
  QmiErrorIncompatibleState = 90;
  QmiErrorNotSupported = 94;
  QmiServiceWlanFirmware = $45;
  QmiHeaderSize = 7;
  { The kernel's error numbers the routines return. }
  QmiErrorInvalidArgument = -22;
  QmiErrorTooSmall = -525;
  QmiErrorFault = -14;

type
  PQmiElementInfo = ^TQmiElementInfo;
  { struct qmi_elem_info. }
  TQmiElementInfo = record
    DataType: LongWord;
    ElementLength: LongWord;
    ElementSize: LongWord;
    ArrayType: LongWord;
    TlvType: Byte;
    Offset: LongWord;
    Elements: PQmiElementInfo;
  end;

  { struct qmi_header (packed, 7 bytes). }
  TQmiHeader = packed record
    MessageType: Byte;
    TransactionId: Word;
    MessageId: Word;
    MessageLength: Word;
  end;
  PQmiHeader = ^TQmiHeader;

  { struct qmi_response_type_v01. }
  TQmiResponseTypeV01 = record
    Result: Word;
    Error: Word;
  end;

const
  QmiResponseTypeV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: QmiSigned2ByteEnum; ElementLength: 1; ElementSize: 2; ArrayType: QmiNoArray;
      TlvType: QmiCommonTlvType; Offset: 0; Elements: nil),
    (DataType: QmiSigned2ByteEnum; ElementLength: 1; ElementSize: 2; ArrayType: QmiNoArray;
      TlvType: QmiCommonTlvType; Offset: 2; Elements: nil),
    (DataType: QmiEndOfTable; ElementLength: 0; ElementSize: 0; ArrayType: QmiNoArray;
      TlvType: QmiCommonTlvType; Offset: 0; Elements: nil));

{ qmi_encode_message: the header and the TLVs into Buffer (Capacity
  bytes, the header's 7 included); the message's length, or a negative
  error. Structure nil sends the header only (a request without TLVs). }
function QmiEncodeMessage(MessageType, MessageId, TransactionId: LongWord; Elements: PQmiElementInfo;
  Structure: Pointer; Buffer: PByte; Capacity: LongWord): Integer;
{ qmi_decode_message: the TLVs after the header into Structure (zeroed
  by the caller); the bytes decoded or a negative error. }
function QmiDecodeMessage(Buffer: PByte; Length: LongWord; Elements: PQmiElementInfo; Structure: Pointer): Integer;
{ qmi_calc_min_msg_len. }
function QmiMinimumMessageLength(Elements: PQmiElementInfo; Level: Integer): Integer;

implementation

uses
  Runtime.Memory;

const
  TlvLengthSize = 2;
  TlvTypeSize = 1;
  OptionalTlvTypeStart = $10;
  ByteMaximum = 255;

function SkipToNextElement(Element: PQmiElementInfo; Level: Integer): PQmiElementInfo;
var
  TlvType: Byte;
begin
  Result := Element;
  if Level > 1 then
    Inc(Result)
  else
    repeat
      TlvType := Result^.TlvType;
      Inc(Result);
    until TlvType <> Result^.TlvType;
end;

function QmiMinimumMessageLength(Elements: PQmiElementInfo; Level: Integer): Integer;
var
  Element: PQmiElementInfo;
begin
  Result := 0;
  if Elements = nil then
    Exit;
  Element := Elements;
  while Element^.DataType <> QmiEndOfTable do
  begin
    if Element^.DataType = QmiOptionalFlag then
    begin
      Element := SkipToNextElement(Element, Level);
      Continue;
    end;
    if Element^.DataType = QmiDataLength then
    begin
      if Element^.ElementSize = 1 then
        Inc(Result, 1)
      else
        Inc(Result, 2);
      Inc(Element);
      Continue;
    end
    else if Element^.DataType = QmiStructure then
    begin
      Inc(Result, QmiMinimumMessageLength(Element^.Elements, Level + 1));
      Inc(Element);
    end
    else if Element^.DataType = QmiString then
    begin
      if Level > 1 then
        if Element^.ElementLength <= ByteMaximum then
          Inc(Result, 1)
        else
          Inc(Result, 2);
      Inc(Result, Integer(Element^.ElementLength * Element^.ElementSize));
      Inc(Element);
    end
    else
    begin
      Inc(Result, Integer(Element^.ElementLength * Element^.ElementSize));
      Inc(Element);
    end;
    { Only the mandatory TLVs count: their type and length. }
    if Level = 1 then
      Inc(Result, TlvTypeSize + TlvLengthSize);
  end;
end;

{ qmi_encode_basic_elem and qmi_decode_basic_elem: little endian on the
  wire, the host's order in the structure. }
function EncodeBasic(Destination: PByte; Source: PByte; Count, Size: LongWord): Integer;
var
  Index, Part: Integer;
  Value: QWord;
begin
  Result := 0;
  if Count = 0 then
    Exit;
  if (Size <> 1) and (Size <> 2) and (Size <> 4) and (Size <> 8) then
    Exit(QmiErrorInvalidArgument);
  for Index := 0 to Integer(Count) - 1 do
  begin
    case Size of
      1: Value := Source^;
      2: Value := PWord(Source)^;
      4: Value := PLongWord(Source)^;
    else
      Value := PQWord(Source)^;
    end;
    for Part := 0 to Integer(Size) - 1 do
      Destination[Part] := Byte(Value shr (8 * Part));
    Inc(Destination, Size);
    Inc(Source, Size);
    Inc(Result, Size);
  end;
end;

function DecodeBasic(Destination: PByte; Source: PByte; Count, Size: LongWord): Integer;
var
  Index, Part: Integer;
  Value: QWord;
begin
  Result := 0;
  if Count = 0 then
    Exit;
  if (Size <> 1) and (Size <> 2) and (Size <> 4) and (Size <> 8) then
    Exit(QmiErrorInvalidArgument);
  for Index := 0 to Integer(Count) - 1 do
  begin
    Value := 0;
    for Part := 0 to Integer(Size) - 1 do
      Value := Value or (QWord(Source[Part]) shl (8 * Part));
    case Size of
      1: Destination^ := Byte(Value);
      2: PWord(Destination)^ := Word(Value);
      4: PLongWord(Destination)^ := LongWord(Value);
    else
      PQWord(Destination)^ := Value;
    end;
    Inc(Destination, Size);
    Inc(Source, Size);
    Inc(Result, Size);
  end;
end;

function Encode(Elements: PQmiElementInfo; Output: PByte; Structure: PByte; OutputLength: LongWord;
  Level: Integer): Integer; forward;
function Decode(Elements: PQmiElementInfo; Structure: PByte; Input: PByte; InputLength: LongWord;
  Level: Integer): Integer; forward;

function EncodeStructure(Element: PQmiElementInfo; Destination, Source: PByte; Count, OutputLength: LongWord;
  Level: Integer): Integer;
var
  Index: LongWord;
  Status, Encoded: Integer;
begin
  Encoded := 0;
  Index := 0;
  while Index < Count do
  begin
    Status := Encode(Element^.Elements, Destination, Source, OutputLength - LongWord(Encoded), Level);
    if Status < 0 then
      Exit(Status);
    Inc(Destination, Status);
    Inc(Source, Element^.ElementSize);
    Inc(Encoded, Status);
    Inc(Index);
  end;
  Result := Encoded;
end;

function StringLength(Text: PByte): LongWord;
begin
  Result := 0;
  while Text[Result] <> 0 do
    Inc(Result);
end;

function EncodeString(Element: PQmiElementInfo; Destination, Source: PByte; OutputLength: LongWord;
  Level: Integer): Integer;
var
  Length, LengthSize: LongWord;
  Status, Encoded: Integer;
begin
  Encoded := 0;
  Length := StringLength(Source);
  if Element^.ElementLength <= ByteMaximum then
    LengthSize := 1
  else
    LengthSize := 2;
  if Length > Element^.ElementLength then
    Exit(QmiErrorInvalidArgument);
  if Level = 1 then
  begin
    if Length + TlvLengthSize + TlvTypeSize > OutputLength then
      Exit(QmiErrorTooSmall);
  end
  else
  begin
    if Length + LengthSize > OutputLength then
      Exit(QmiErrorTooSmall);
    Status := EncodeBasic(Destination, @Length, 1, LengthSize);
    if Status < 0 then
      Exit(Status);
    Inc(Encoded, Status);
  end;
  Status := EncodeBasic(Destination + Encoded, Source, Length, Element^.ElementSize);
  if Status < 0 then
    Exit(Status);
  Result := Encoded + Status;
end;

procedure EncodeTlv(TlvType: Byte; Length: LongWord; Destination: PByte);
begin
  Destination[0] := TlvType;
  Destination[1] := Byte(Length);
  Destination[2] := Byte(Length shr 8);
end;

{ qmi_encode. }
function Encode(Elements: PQmiElementInfo; Output: PByte; Structure: PByte; OutputLength: LongWord;
  Level: Integer): Integer;
var
  Element: PQmiElementInfo;
  OptionalValue: Byte;
  DataLengthValue, DataLengthSize, TlvLength, EncodedBytes: LongWord;
  Destination, TlvPointer, Source: PByte;
  TlvType: Byte;
  EncodeTlvNow: Boolean;
  Status: Integer;
  Value8: Byte;
  Value16: Word;

  procedure Advance;
  begin
    Inc(Destination, Status);
    Inc(EncodedBytes, Status);
    Inc(TlvLength, Status);
    Inc(Element);
    EncodeTlvNow := True;
  end;

begin
  if Elements = nil then
    Exit(0);
  Element := Elements;
  OptionalValue := 0;
  DataLengthValue := 0;
  Destination := Output;
  TlvPointer := Destination;
  TlvLength := 0;
  EncodedBytes := 0;
  EncodeTlvNow := False;
  if Level = 1 then
    Inc(Destination, TlvLengthSize + TlvTypeSize);
  while Element^.DataType <> QmiEndOfTable do
  begin
    Source := Structure + Element^.Offset;
    TlvType := Element^.TlvType;
    if Element^.ArrayType = QmiNoArray then
      DataLengthValue := 1
    else if Element^.ArrayType = QmiStaticArray then
      DataLengthValue := Element^.ElementLength
    else if (DataLengthValue <= 0) or (Element^.ElementLength < DataLengthValue) then
      Exit(QmiErrorInvalidArgument);
    case Element^.DataType of
      QmiOptionalFlag:
        begin
          Status := EncodeBasic(@OptionalValue, Source, 1, 1);
          if Status < 0 then
            Exit(Status);
          if OptionalValue <> 0 then
            Inc(Element)
          else
            Element := SkipToNextElement(Element, Level);
        end;
      QmiDataLength:
        begin
          DataLengthValue := PLongWord(Source)^;
          if Element^.ElementSize = 1 then
            DataLengthSize := 1
          else
            DataLengthSize := 2;
          if DataLengthSize + EncodedBytes + TlvLengthSize + TlvTypeSize > OutputLength then
            Exit(QmiErrorTooSmall);
          if DataLengthSize = 1 then
          begin
            Value8 := Byte(DataLengthValue);
            Status := EncodeBasic(Destination, @Value8, 1, DataLengthSize);
          end
          else
          begin
            Value16 := Word(DataLengthValue);
            Status := EncodeBasic(Destination, @Value16, 1, DataLengthSize);
          end;
          if Status < 0 then
            Exit(Status);
          Advance;
          if DataLengthValue = 0 then
            Element := SkipToNextElement(Element, Level)
          else
            EncodeTlvNow := False;
        end;
      QmiUnsigned1Byte, QmiUnsigned2Byte, QmiUnsigned4Byte, QmiUnsigned8Byte, QmiSigned2ByteEnum,
      QmiSigned4ByteEnum:
        begin
          if DataLengthValue * Element^.ElementSize + EncodedBytes + TlvLengthSize + TlvTypeSize > OutputLength then
            Exit(QmiErrorTooSmall);
          Status := EncodeBasic(Destination, Source, DataLengthValue, Element^.ElementSize);
          if Status < 0 then
            Exit(Status);
          Advance;
        end;
      QmiStructure:
        begin
          Status := EncodeStructure(Element, Destination, Source, DataLengthValue, OutputLength - EncodedBytes,
            Level + 1);
          if Status < 0 then
            Exit(Status);
          Advance;
        end;
      QmiString:
        begin
          Status := EncodeString(Element, Destination, Source, OutputLength - EncodedBytes, Level);
          if Status < 0 then
            Exit(Status);
          Advance;
        end;
    else
      Exit(QmiErrorInvalidArgument);
    end;
    if EncodeTlvNow and (Level = 1) then
    begin
      EncodeTlv(TlvType, TlvLength, TlvPointer);
      Inc(EncodedBytes, TlvTypeSize + TlvLengthSize);
      TlvPointer := Destination;
      TlvLength := 0;
      Inc(Destination, TlvLengthSize + TlvTypeSize);
      EncodeTlvNow := False;
    end;
  end;
  Result := Integer(EncodedBytes);
end;

function DecodeStructure(Element: PQmiElementInfo; Destination, Source: PByte; Count, TlvLength: LongWord;
  Level: Integer): Integer;
var
  Index: LongWord;
  Status: Integer;
  Decoded: LongWord;
begin
  Decoded := 0;
  Index := 0;
  while (Index < Count) and (Decoded < TlvLength) do
  begin
    Status := Decode(Element^.Elements, Destination, Source, TlvLength - Decoded, Level);
    if Status < 0 then
      Exit(Status);
    Inc(Source, Status);
    Inc(Destination, Element^.ElementSize);
    Inc(Decoded, Status);
    Inc(Index);
  end;
  if ((Level <= 2) and (Decoded <> TlvLength)) or ((Level > 2) and ((Index < Count) or (Decoded > TlvLength))) then
    Exit(QmiErrorFault);
  Result := Integer(Decoded);
end;

function DecodeString(Element: PQmiElementInfo; Destination, Source: PByte; TlvLength: LongWord;
  Level: Integer): Integer;
var
  Status, Decoded: Integer;
  Length, LengthSize: LongWord;
  Value8: Byte;
  Value16: Word;
begin
  Decoded := 0;
  if Level = 1 then
    Length := TlvLength
  else
  begin
    if Element^.ElementLength <= ByteMaximum then
      LengthSize := 1
    else
      LengthSize := 2;
    if LengthSize = 1 then
    begin
      Status := DecodeBasic(@Value8, Source, 1, LengthSize);
      if Status < 0 then
        Exit(Status);
      Length := Value8;
    end
    else
    begin
      Status := DecodeBasic(@Value16, Source, 1, LengthSize);
      if Status < 0 then
        Exit(Status);
      Length := Value16;
    end;
    Inc(Decoded, Status);
  end;
  if Length >= Element^.ElementLength then
    Exit(QmiErrorTooSmall)
  else if Length > TlvLength then
    Exit(QmiErrorFault);
  Status := DecodeBasic(Destination, Source + Decoded, Length, Element^.ElementSize);
  if Status < 0 then
    Exit(Status);
  Destination[Length] := 0;
  Result := Decoded + Status;
end;

function FindElement(Elements: PQmiElementInfo; TlvType: LongWord): PQmiElementInfo;
begin
  Result := Elements;
  while Result^.DataType <> QmiEndOfTable do
  begin
    if Result^.TlvType = Byte(TlvType) then
      Exit;
    Inc(Result);
  end;
  Result := nil;
end;

{ qmi_decode. }
function Decode(Elements: PQmiElementInfo; Structure: PByte; Input: PByte; InputLength: LongWord;
  Level: Integer): Integer;
var
  Element: PQmiElementInfo;
  OptionalValue: Byte;
  DataLengthValue, DataLengthSize, TlvLength, TlvType, DecodedBytes: LongWord;
  Destination, Source: PByte;
  Status: Integer;
  Value8: Byte;
  Value16: Word;
begin
  Element := Elements;
  OptionalValue := 1;
  DataLengthValue := 0;
  TlvLength := 0;
  DecodedBytes := 0;
  Source := Input;
  while DecodedBytes < InputLength do
  begin
    if (Level >= 2) and (Element^.DataType = QmiEndOfTable) then
      Exit(Integer(DecodedBytes));
    if Level = 1 then
    begin
      TlvType := Source[0];
      TlvLength := Source[1] or (LongWord(Source[2]) shl 8);
      Inc(Source, TlvTypeSize + TlvLengthSize);
      Inc(DecodedBytes, TlvTypeSize + TlvLengthSize);
      Element := FindElement(Elements, TlvType);
      if (Element = nil) and (TlvType < OptionalTlvTypeStart) then
        Exit(QmiErrorInvalidArgument)
      else if Element = nil then
      begin
        Inc(Source, TlvLength);
        Inc(DecodedBytes, TlvLength);
        Continue;
      end;
    end
    else
      TlvLength := InputLength - DecodedBytes;
    Destination := Structure + Element^.Offset;
    if Element^.DataType = QmiOptionalFlag then
    begin
      Destination^ := OptionalValue;
      Inc(Element);
      Destination := Structure + Element^.Offset;
    end;
    if Element^.DataType = QmiDataLength then
    begin
      if Element^.ElementSize = 1 then
        DataLengthSize := 1
      else
        DataLengthSize := 2;
      if DataLengthSize = 1 then
      begin
        Status := DecodeBasic(@Value8, Source, 1, DataLengthSize);
        if Status < 0 then
          Exit(Status);
        DataLengthValue := Value8;
      end
      else
      begin
        Status := DecodeBasic(@Value16, Source, 1, DataLengthSize);
        if Status < 0 then
          Exit(Status);
        DataLengthValue := Value16;
      end;
      PLongWord(Destination)^ := DataLengthValue;
      Inc(Element);
      Destination := Structure + Element^.Offset;
      Dec(TlvLength, DataLengthSize);
      Inc(Source, Status);
      Inc(DecodedBytes, Status);
    end;
    if Element^.ArrayType = QmiNoArray then
      DataLengthValue := 1
    else if Element^.ArrayType = QmiStaticArray then
      DataLengthValue := Element^.ElementLength
    else if DataLengthValue > Element^.ElementLength then
      Exit(QmiErrorTooSmall);
    case Element^.DataType of
      QmiUnsigned1Byte, QmiUnsigned2Byte, QmiUnsigned4Byte, QmiUnsigned8Byte, QmiSigned2ByteEnum,
      QmiSigned4ByteEnum:
        Status := DecodeBasic(Destination, Source, DataLengthValue, Element^.ElementSize);
      QmiStructure:
        Status := DecodeStructure(Element, Destination, Source, DataLengthValue, TlvLength, Level + 1);
      QmiString:
        Status := DecodeString(Element, Destination, Source, TlvLength, Level);
    else
      Exit(QmiErrorInvalidArgument);
    end;
    if Status < 0 then
      Exit(Status);
    Inc(Source, Status);
    Inc(DecodedBytes, Status);
    Inc(Element);
  end;
  Result := Integer(DecodedBytes);
end;

function QmiEncodeMessage(MessageType, MessageId, TransactionId: LongWord; Elements: PQmiElementInfo;
  Structure: Pointer; Buffer: PByte; Capacity: LongWord): Integer;
var
  Header: PQmiHeader;
  MessageLength: Integer;
begin
  if Capacity < QmiHeaderSize then
    Exit(QmiErrorTooSmall);
  if (Structure = nil) and (QmiMinimumMessageLength(Elements, 1) <> 0) then
    Exit(QmiErrorInvalidArgument);
  ZeroMemory(Buffer, Capacity);
  MessageLength := 0;
  if Structure <> nil then
  begin
    MessageLength := Encode(Elements, Buffer + QmiHeaderSize, Structure, Capacity - QmiHeaderSize, 1);
    if MessageLength < 0 then
      Exit(MessageLength);
  end;
  Header := PQmiHeader(Buffer);
  Header^.MessageType := MessageType;
  Header^.TransactionId := TransactionId;
  Header^.MessageId := MessageId;
  Header^.MessageLength := MessageLength;
  Result := QmiHeaderSize + MessageLength;
end;

function QmiDecodeMessage(Buffer: PByte; Length: LongWord; Elements: PQmiElementInfo; Structure: Pointer): Integer;
begin
  if Elements = nil then
    Exit(QmiErrorInvalidArgument);
  if (Structure = nil) or (Buffer = nil) or (Length = 0) then
    Exit(QmiErrorInvalidArgument);
  Result := Decode(Elements, Structure, Buffer + QmiHeaderSize, Length - QmiHeaderSize, 1);
end;

end.
