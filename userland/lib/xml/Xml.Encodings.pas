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
  From bytes to the UTF-8 text the parser reads: the encoding is found
  as XML 1.0 appendix F says (a byte order mark, else the first four
  bytes, then the encoding declaration read in that family), and the
  bytes are decoded, line breaks normalized (CR LF and lone CR become
  LF, section 2.11) and every character checked against the Char
  production.

  UTF-8, UTF-16 (little and big endian, by its byte order mark or the
  "<?" it starts with), ISO-8859-1, US-ASCII and windows-1252 are read.
  Anything else (UCS-4, EBCDIC, Shift_JIS ...) is refused with a
  message that names it. A caller may force an encoding it knows from
  elsewhere (a Content-Type header).

  The decoder is fed in chunks of any size (a multi-byte sequence or a
  CR LF may be split between them). What it decoded is taken with
  TakeText; once bytes go wrong it stops, keeps the text before them
  and says why in FailureMessage: the parser reports the error when it
  reaches that point, with its line and column.
}
unit Xml.Encodings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Characters;

type
  TXmlEncoding = (encUnknown, encUtf8, encUtf16LE, encUtf16BE, encLatin1, encAscii, encWindows1252);

  TXmlDecoderStage = (dsDetecting, dsReadingDeclaration, dsDecoding, dsFailed);

  TXmlByteDecoder = class
  private
    FStage: TXmlDecoderStage;
    FPending: RawByteString;
    FFinished: Boolean;
    FEncoding: TXmlEncoding;
    FFamily: TXmlEncoding;
    FHasByteOrderMark: Boolean;
    FForcedEncoding: string;
    FDeclaredEncoding: string;
    FOutput: TXmlTextBuffer;
    FLastWasCarriageReturn: Boolean;
    FFailureMessage: string;
    FBytesRead: Int64;
    procedure Fail(const Message: string);
    procedure Detect;
    procedure ReadDeclaration;
    procedure ChooseEncoding(const Declared: string);
    procedure DecodePending;
    function DecodeUtf8Bytes(const Bytes: RawByteString; Final: Boolean): Integer;
    function DecodeUtf16Bytes(const Bytes: RawByteString; Final, BigEndian: Boolean): Integer;
    procedure DecodeSingleBytes(const Bytes: RawByteString);
    procedure Emit(CodePoint: LongWord); inline;
    procedure Step;
  public
    { ForcedEncoding: an encoding name from outside the document, '' to
      detect it. }
    constructor Create(const ForcedEncoding: string = '');
    procedure Feed(Data: PByte; Count: Integer);
    procedure FeedBytes(const Bytes: RawByteString);
    { No more bytes will come. }
    procedure Finish;
    { The text decoded since the last call. }
    function TakeText: string;
    function Failed: Boolean;
    property FailureMessage: string read FFailureMessage;
    property Encoding: TXmlEncoding read FEncoding;
    { The encoding's name as the encoding declaration gave it ('' when
      there was none). }
    property DeclaredEncoding: string read FDeclaredEncoding;
    property HasByteOrderMark: Boolean read FHasByteOrderMark;
    property BytesRead: Int64 read FBytesRead;
  end;

{ An encoding name (case-insensitive, with its aliases), encUnknown
  when the library cannot read it. }
function XmlEncodingFromName(const Name: string): TXmlEncoding;
function XmlEncodingName(Encoding: TXmlEncoding): string;
{ The EncName production: [A-Za-z] ([A-Za-z0-9._] | '-')*. }
function IsValidEncodingName(const Name: string): Boolean;

implementation

const
  { windows-1252's 0x80 .. 0x9F; 0 where the code page has nothing. }
  Windows1252High: array[$80..$9F] of Word = (
    $20AC, 0, $201A, $0192, $201E, $2026, $2020, $2021, $02C6, $2030, $0160, $2039, $0152, 0, $017D, 0,
    0, $2018, $2019, $201C, $201D, $2022, $2013, $2014, $02DC, $2122, $0161, $203A, $0153, 0, $017E, $0178);
  { How far into the document the declaration's end is looked for. }
  DeclarationSearchLimit = 4096;

function XmlEncodingFromName(const Name: string): TXmlEncoding;
var
  Upper: string;
begin
  Upper := UpperCase(Name);
  if (Upper = 'UTF-8') or (Upper = 'UTF8') then
    Result := encUtf8
  else if (Upper = 'UTF-16') or (Upper = 'UTF16') or (Upper = 'ISO-10646-UCS-2') or (Upper = 'UCS-2') or
    (Upper = 'CSUNICODE') then
    Result := encUtf16LE
  else if Upper = 'UTF-16LE' then
    Result := encUtf16LE
  else if Upper = 'UTF-16BE' then
    Result := encUtf16BE
  else if (Upper = 'ISO-8859-1') or (Upper = 'ISO_8859-1') or (Upper = 'LATIN1') or (Upper = 'L1') or
    (Upper = 'ISO8859-1') or (Upper = 'IBM819') or (Upper = 'CP819') or (Upper = 'CSISOLATIN1') or
    (Upper = 'ISO-IR-100') or (Upper = 'ISO_8859-1:1987') then
    Result := encLatin1
  else if (Upper = 'US-ASCII') or (Upper = 'ASCII') or (Upper = 'ANSI_X3.4-1968') or (Upper = 'ISO-IR-6') or
    (Upper = 'US') or (Upper = 'IBM367') or (Upper = 'CP367') or (Upper = 'CSASCII') or (Upper = 'ISO646-US') then
    Result := encAscii
  else if (Upper = 'WINDOWS-1252') or (Upper = 'CP1252') then
    Result := encWindows1252
  else
    Result := encUnknown;
end;

function XmlEncodingName(Encoding: TXmlEncoding): string;
begin
  case Encoding of
    encUtf8: Result := 'UTF-8';
    encUtf16LE: Result := 'UTF-16LE';
    encUtf16BE: Result := 'UTF-16BE';
    encLatin1: Result := 'ISO-8859-1';
    encAscii: Result := 'US-ASCII';
    encWindows1252: Result := 'windows-1252';
  else
    Result := '';
  end;
end;

function IsValidEncodingName(const Name: string): Boolean;
var
  Index: Integer;
begin
  if (Name = '') or not (Name[1] in ['A'..'Z', 'a'..'z']) then
    Exit(False);
  for Index := 2 to Length(Name) do
    if not (Name[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-']) then
      Exit(False);
  Result := True;
end;

constructor TXmlByteDecoder.Create(const ForcedEncoding: string);
begin
  inherited Create;
  FOutput.Clear;
  FForcedEncoding := ForcedEncoding;
  FStage := dsDetecting;
end;

procedure TXmlByteDecoder.Fail(const Message: string);
begin
  if FFailureMessage = '' then
    FFailureMessage := Message;
  { The pending bytes are dropped by Step, not here: a decoding loop
    may still be reading them. }
  FStage := dsFailed;
end;

procedure TXmlByteDecoder.Feed(Data: PByte; Count: Integer);
var
  Start: Integer;
begin
  if (Count <= 0) or (FStage = dsFailed) then
    Exit;
  Inc(FBytesRead, Count);
  Start := Length(FPending);
  SetLength(FPending, Start + Count);
  Move(Data^, FPending[Start + 1], Count);
  Step;
end;

procedure TXmlByteDecoder.FeedBytes(const Bytes: RawByteString);
begin
  if Bytes <> '' then
    Feed(PByte(PChar(Bytes)), Length(Bytes));
end;

procedure TXmlByteDecoder.Finish;
begin
  FFinished := True;
  Step;
end;

procedure TXmlByteDecoder.Step;
begin
  if FStage = dsDetecting then
    Detect;
  if FStage = dsReadingDeclaration then
    ReadDeclaration;
  if FStage = dsDecoding then
    DecodePending;
  if FStage = dsFailed then
    FPending := '';
end;

function TXmlByteDecoder.Failed: Boolean;
begin
  Result := FFailureMessage <> '';
end;

function TXmlByteDecoder.TakeText: string;
begin
  Result := FOutput.ToString;
  FOutput.Clear;
end;

procedure TXmlByteDecoder.Detect;
var
  B0, B1, B2, B3: Byte;
  Forced: TXmlEncoding;
begin
  if (Length(FPending) < 4) and not FFinished then
    Exit;
  B0 := 0; B1 := 0; B2 := 0; B3 := 0;
  if Length(FPending) >= 1 then B0 := Ord(FPending[1]);
  if Length(FPending) >= 2 then B1 := Ord(FPending[2]);
  if Length(FPending) >= 3 then B2 := Ord(FPending[3]);
  if Length(FPending) >= 4 then B3 := Ord(FPending[4]);
  if FForcedEncoding <> '' then
  begin
    Forced := XmlEncodingFromName(FForcedEncoding);
    if Forced = encUnknown then
    begin
      Fail('the encoding "' + FForcedEncoding + '" is not supported (libxml reads UTF-8, UTF-16, ISO-8859-1, ' +
        'US-ASCII and windows-1252)');
      Exit;
    end;
    if (UpperCase(FForcedEncoding) = 'UTF-16') and (B0 = $FE) and (B1 = $FF) then
      Forced := encUtf16BE;
    FEncoding := Forced;
    { A byte order mark of the same encoding is not text. }
    if (Forced = encUtf8) and (B0 = $EF) and (B1 = $BB) and (B2 = $BF) then
      Delete(FPending, 1, 3)
    else if ((Forced = encUtf16LE) and (B0 = $FF) and (B1 = $FE)) or
      ((Forced = encUtf16BE) and (B0 = $FE) and (B1 = $FF)) then
      Delete(FPending, 1, 2);
    FStage := dsDecoding;
    Exit;
  end;
  if (B0 = $EF) and (B1 = $BB) and (B2 = $BF) then
  begin
    FFamily := encUtf8;
    FHasByteOrderMark := True;
    Delete(FPending, 1, 3);
  end
  else if ((B0 = 0) and (B1 = 0) and (B2 = $FE) and (B3 = $FF)) or ((B0 = $FF) and (B1 = $FE) and (B2 = 0) and (B3 = 0)) or
    ((B0 = 0) and (B1 = 0) and (B2 = 0) and (B3 = $3C)) or ((B0 = $3C) and (B1 = 0) and (B2 = 0) and (B3 = 0)) or
    ((B0 = 0) and (B1 = 0) and (B2 = $3C) and (B3 = 0)) or ((B0 = 0) and (B1 = $3C) and (B2 = 0) and (B3 = 0)) then
  begin
    Fail('the document is in UCS-4, which is not supported');
    Exit;
  end
  else if (B0 = $FE) and (B1 = $FF) then
  begin
    FFamily := encUtf16BE;
    FHasByteOrderMark := True;
    Delete(FPending, 1, 2);
  end
  else if (B0 = $FF) and (B1 = $FE) then
  begin
    FFamily := encUtf16LE;
    FHasByteOrderMark := True;
    Delete(FPending, 1, 2);
  end
  else if (B0 = 0) and (B1 = $3C) and (B2 = 0) and (B3 = $3F) then
    FFamily := encUtf16BE
  else if (B0 = $3C) and (B1 = 0) and (B2 = $3F) and (B3 = 0) then
    FFamily := encUtf16LE
  else if (B0 = $4C) and (B1 = $6F) and (B2 = $A7) and (B3 = $94) then
  begin
    Fail('the document is in EBCDIC, which is not supported');
    Exit;
  end
  else
    FFamily := encUtf8;
  FStage := dsReadingDeclaration;
end;

{ The declaration's characters read in the family found (each UTF-16
  code unit, each byte otherwise, as an ASCII character). }
procedure TXmlByteDecoder.ReadDeclaration;
var
  Prefix: string;
  UnitSize, Index, Units, Found, Start: Integer;
  Code: Word;
  Declared: string;
  Quote: Char;
begin
  if FFamily in [encUtf16LE, encUtf16BE] then
    UnitSize := 2
  else
    UnitSize := 1;
  Units := Length(FPending) div UnitSize;
  if Units > DeclarationSearchLimit then
    Units := DeclarationSearchLimit;
  Prefix := '';
  SetLength(Prefix, Units);
  for Index := 1 to Units do
  begin
    if UnitSize = 1 then
      Code := Ord(FPending[Index])
    else if FFamily = encUtf16LE then
      Code := Ord(FPending[2 * Index - 1]) or (Word(Ord(FPending[2 * Index])) shl 8)
    else
      Code := (Word(Ord(FPending[2 * Index - 1])) shl 8) or Ord(FPending[2 * Index]);
    if Code < $80 then
      Prefix[Index] := Chr(Code)
    else
      Prefix[Index] := #$80;
  end;
  Declared := '';
  if (Length(Prefix) >= 6) and (Copy(Prefix, 1, 5) = '<?xml') and IsXmlWhitespace(Prefix[6]) then
  begin
    Found := Pos('?>', Prefix);
    if (Found = 0) and not FFinished and (Units < DeclarationSearchLimit) then
      Exit;
    if Found = 0 then
      Found := Length(Prefix) + 1;
    Prefix := Copy(Prefix, 1, Found - 1);
    Index := Pos('encoding', Prefix);
    if (Index > 0) and IsXmlWhitespace(Prefix[Index - 1]) then
    begin
      Inc(Index, 8);
      while (Index <= Length(Prefix)) and IsXmlWhitespace(Prefix[Index]) do
        Inc(Index);
      if (Index <= Length(Prefix)) and (Prefix[Index] = '=') then
      begin
        Inc(Index);
        while (Index <= Length(Prefix)) and IsXmlWhitespace(Prefix[Index]) do
          Inc(Index);
        if (Index <= Length(Prefix)) and (Prefix[Index] in ['"', '''']) then
        begin
          Quote := Prefix[Index];
          Start := Index + 1;
          Index := Start;
          while (Index <= Length(Prefix)) and (Prefix[Index] <> Quote) do
            Inc(Index);
          Declared := Copy(Prefix, Start, Index - Start);
        end;
      end;
    end;
  end
  else if (Length(Prefix) < 6) and not FFinished and (Copy('<?xml', 1, Length(Prefix)) = Copy(Prefix, 1, 5)) then
    Exit;
  ChooseEncoding(Declared);
  if FStage <> dsFailed then
    FStage := dsDecoding;
end;

procedure TXmlByteDecoder.ChooseEncoding(const Declared: string);
var
  Named: TXmlEncoding;
begin
  FDeclaredEncoding := Declared;
  if Declared = '' then
  begin
    FEncoding := FFamily;
    Exit;
  end;
  Named := XmlEncodingFromName(Declared);
  case FFamily of
    encUtf16LE, encUtf16BE:
      if Named in [encUtf16LE, encUtf16BE] then
        FEncoding := FFamily
      else
        Fail('the document is in UTF-16 but its encoding declaration says "' + Declared + '"');
  else
    if FHasByteOrderMark and (Named <> encUtf8) then
      Fail('the document has a UTF-8 byte order mark but its encoding declaration says "' + Declared + '"')
    else if Named in [encUtf16LE, encUtf16BE] then
      Fail('the encoding declaration says "' + Declared + '" but the document is not in UTF-16 ' +
        '(it has no byte order mark)')
    else if Named = encUnknown then
      Fail('the encoding "' + Declared + '" is not supported (libxml reads UTF-8, UTF-16, ISO-8859-1, ' +
        'US-ASCII and windows-1252)')
    else
      FEncoding := Named;
  end;
end;

procedure TXmlByteDecoder.Emit(CodePoint: LongWord);
begin
  if CodePoint = 13 then
  begin
    FOutput.AppendChar(#10);
    FLastWasCarriageReturn := True;
    Exit;
  end;
  if (CodePoint = 10) and FLastWasCarriageReturn then
  begin
    FLastWasCarriageReturn := False;
    Exit;
  end;
  FLastWasCarriageReturn := False;
  if CodePoint < $80 then
  begin
    if (CodePoint < $20) and (CodePoint <> 9) and (CodePoint <> 10) then
    begin
      Fail('the character U+' + IntToHex(CodePoint, 4) + ' is not allowed in XML');
      Exit;
    end;
    FOutput.AppendChar(Chr(CodePoint));
  end
  else if not IsXmlCharacter(CodePoint) then
    Fail('the character U+' + IntToHex(CodePoint, 4) + ' is not allowed in XML')
  else
    FOutput.AppendCodePoint(CodePoint);
end;

{ Decodes the complete sequences of Bytes; the number of bytes used. }
function TXmlByteDecoder.DecodeUtf8Bytes(const Bytes: RawByteString; Final: Boolean): Integer;
var
  Index, Count, Offset: Integer;
  Lead, Next: Byte;
  CodePoint, Minimum: LongWord;
begin
  Index := 1;
  while (Index <= Length(Bytes)) and (FStage <> dsFailed) do
  begin
    Lead := Ord(Bytes[Index]);
    if Lead < $80 then
    begin
      Emit(Lead);
      Inc(Index);
      Continue;
    end;
    case Lead of
      $C2..$DF: begin Count := 2; CodePoint := Lead and $1F; Minimum := $80; end;
      $E0..$EF: begin Count := 3; CodePoint := Lead and $0F; Minimum := $800; end;
      $F0..$F4: begin Count := 4; CodePoint := Lead and $07; Minimum := $10000; end;
    else
      Fail('the byte 0x' + IntToHex(Lead, 2) + ' is not UTF-8 (the document is not in its encoding)');
      Break;
    end;
    if Index + Count - 1 > Length(Bytes) then
    begin
      { A sequence split between chunks waits for the rest. }
      for Offset := Index + 1 to Length(Bytes) do
        if (Ord(Bytes[Offset]) and $C0) <> $80 then
        begin
          Fail('the bytes are not UTF-8 (the document is not in its encoding)');
          Exit(Length(Bytes));
        end;
      if Final then
        Fail('the document ends inside a UTF-8 sequence');
      Break;
    end;
    for Offset := 1 to Count - 1 do
    begin
      Next := Ord(Bytes[Index + Offset]);
      if (Next and $C0) <> $80 then
      begin
        Fail('the bytes are not UTF-8 (the document is not in its encoding)');
        Exit(Length(Bytes));
      end;
      CodePoint := (CodePoint shl 6) or (Next and $3F);
    end;
    if (CodePoint < Minimum) or (CodePoint > $10FFFF) or ((CodePoint >= $D800) and (CodePoint <= $DFFF)) then
    begin
      Fail('the bytes are not UTF-8 (an overlong sequence or a surrogate)');
      Break;
    end;
    Emit(CodePoint);
    Inc(Index, Count);
  end;
  Result := Index - 1;
end;

function TXmlByteDecoder.DecodeUtf16Bytes(const Bytes: RawByteString; Final, BigEndian: Boolean): Integer;
var
  Index: Integer;
  Unit1, Unit2: LongWord;

  function UnitAt(Position: Integer): LongWord;
  begin
    if BigEndian then
      Result := (LongWord(Ord(Bytes[Position])) shl 8) or Ord(Bytes[Position + 1])
    else
      Result := (LongWord(Ord(Bytes[Position + 1])) shl 8) or Ord(Bytes[Position]);
  end;

begin
  Index := 1;
  while (Index + 1 <= Length(Bytes)) and (FStage <> dsFailed) do
  begin
    Unit1 := UnitAt(Index);
    if (Unit1 >= $D800) and (Unit1 <= $DBFF) then
    begin
      if Index + 3 > Length(Bytes) then
        Break;
      Unit2 := UnitAt(Index + 2);
      if (Unit2 < $DC00) or (Unit2 > $DFFF) then
      begin
        Fail('an unpaired UTF-16 surrogate');
        Break;
      end;
      Emit($10000 + ((Unit1 - $D800) shl 10) + (Unit2 - $DC00));
      Inc(Index, 4);
    end
    else if (Unit1 >= $DC00) and (Unit1 <= $DFFF) then
    begin
      Fail('an unpaired UTF-16 surrogate');
      Break;
    end
    else
    begin
      Emit(Unit1);
      Inc(Index, 2);
    end;
  end;
  Result := Index - 1;
  if Final and (Result < Length(Bytes)) and (FStage <> dsFailed) then
    Fail('the document ends inside a UTF-16 character');
end;

procedure TXmlByteDecoder.DecodeSingleBytes(const Bytes: RawByteString);
var
  Index: Integer;
  Value: Byte;
begin
  for Index := 1 to Length(Bytes) do
  begin
    if FStage = dsFailed then
      Exit;
    Value := Ord(Bytes[Index]);
    case FEncoding of
      encAscii:
        if Value >= $80 then
          Fail('the byte 0x' + IntToHex(Value, 2) + ' is not US-ASCII (the document is not in its encoding)')
        else
          Emit(Value);
      encWindows1252:
        if (Value >= $80) and (Value <= $9F) then
        begin
          if Windows1252High[Value] = 0 then
            Fail('the byte 0x' + IntToHex(Value, 2) + ' is not windows-1252')
          else
            Emit(Windows1252High[Value]);
        end
        else
          Emit(Value);
    else
      Emit(Value);
    end;
  end;
end;

procedure TXmlByteDecoder.DecodePending;
var
  Used: Integer;
begin
  case FEncoding of
    encUtf8:
      Used := DecodeUtf8Bytes(FPending, FFinished);
    encUtf16LE, encUtf16BE:
      Used := DecodeUtf16Bytes(FPending, FFinished, FEncoding = encUtf16BE);
  else
    DecodeSingleBytes(FPending);
    Used := Length(FPending);
  end;
  if FStage = dsFailed then
    FPending := ''
  else if Used >= Length(FPending) then
    FPending := ''
  else if Used > 0 then
    Delete(FPending, 1, Used);
end;

end.
