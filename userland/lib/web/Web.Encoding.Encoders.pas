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
  Encoders (Encoding Standard, section 4): text (UTF-8, as the DOM keeps
  it) to the bytes of an encoding, for form submission and the query of
  URLs in legacy-encoded documents. An encoder takes one scalar value at
  a time and says when the encoding has no bytes for it; the two error
  modes on top of that are "html" (the code point as a decimal character
  reference, form submission) and the URL Standard's "percent-encode
  after encoding" (the reference as %26%23...%3B). The multi-byte
  encoders are in Web.Encoding.MultiByteEncoders.
}
unit Web.Encoding.Encoders;

{$mode objfpc}
{$H+}

interface

uses
  Url.PercentEncoding,
  Url.Parser,
  Web.TextBuffers,
  Web.Encoding.Labels;

type
  TTextEncoder = class
  protected
    FEncoding: TTextEncoding;
  public
    constructor Create(EncodedEncoding: TTextEncoding); virtual;
    { Appends the bytes of CodePoint (a scalar value) to Output. False when
      the encoding has none: ErrorCodePoint is then the code point to
      report (usually CodePoint itself). }
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
      virtual; abstract;
    { The end of the input (ISO-2022-JP returns to ASCII). }
    procedure Finish(Output: TTextBuffer); virtual;
    property Encoding: TTextEncoding read FEncoding;
  end;

  TTextEncoderClass = class of TTextEncoder;

  TUtf8Encoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

  TSingleByteEncoder = class(TTextEncoder)
  private
    FIndex: Integer;
  public
    constructor Create(EncodedEncoding: TTextEncoding); override;
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

  TUserDefinedEncoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

{ The encoder for Encoding's output encoding (UTF-8 for replacement and
  UTF-16). }
function CreateEncoder(Encoding: TTextEncoding): TTextEncoder;
{ Encode with the "html" error mode: code points the encoding lacks become
  "&#N;". }
function EncodeText(const Text: string; Encoding: TTextEncoding): string;
{ The URL Standard's "percent-encode after encoding": Text encoded, the
  bytes in EncodeSet as %XX, code points the encoding lacks as
  %26%23N%3B; SpaceAsPlus for form encoding. }
function PercentEncodeAfterEncoding(Encoding: TTextEncoding; const Text: string; EncodeSet: TPercentEncodeSet;
  SpaceAsPlus: Boolean = False): string;
{ The URL parser's query encoder for a document whose character set is
  CharacterSet (an encoding's name): nil for UTF-8 and unknown names. }
function QueryEncoderFor(const CharacterSet: string): TUrlQueryEncoder;

implementation

uses
  SysUtils,
  Web.Encoding.Utf8,
  Web.Encoding.SingleByteDecoder,
  Web.Encoding.MultiByteEncoders;

type
  TQueryPercentEncoder = class
  private
    FEncoding: TTextEncoding;
  public
    constructor Create(QueryEncoding: TTextEncoding);
    function EncodeQuery(const Text: string; EncodeSet: TPercentEncodeSet): string;
  end;

var
  QueryEncoders: array[TTextEncoding] of TQueryPercentEncoder;

constructor TQueryPercentEncoder.Create(QueryEncoding: TTextEncoding);
begin
  inherited Create;
  FEncoding := QueryEncoding;
end;

function TQueryPercentEncoder.EncodeQuery(const Text: string; EncodeSet: TPercentEncodeSet): string;
begin
  Result := PercentEncodeAfterEncoding(FEncoding, Text, EncodeSet);
end;

function QueryEncoderFor(const CharacterSet: string): TUrlQueryEncoder;
var
  Encoding: TTextEncoding;
begin
  Result := nil;
  if (CharacterSet = '') or (CharacterSet = 'UTF-8') or not EncodingForLabel(CharacterSet, Encoding) then
    Exit;
  Encoding := OutputEncoding(Encoding);
  if Encoding <> TextEncodingUtf8 then
    Result := @QueryEncoders[Encoding].EncodeQuery;
end;

constructor TTextEncoder.Create(EncodedEncoding: TTextEncoding);
begin
  inherited Create;
  FEncoding := EncodedEncoding;
end;

procedure TTextEncoder.Finish(Output: TTextBuffer);
begin
end;

function TUtf8Encoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
begin
  ErrorCodePoint := 0;
  Output.AppendCodePoint(CodePoint);
  Result := True;
end;

constructor TSingleByteEncoder.Create(EncodedEncoding: TTextEncoding);
begin
  inherited Create(EncodedEncoding);
  FIndex := SingleByteIndexOf[EncodedEncoding];
end;

function TSingleByteEncoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer: Integer;
begin
  ErrorCodePoint := 0;
  if CodePoint < $80 then
  begin
    Output.AppendChar(Chr(CodePoint));
    Exit(True);
  end;
  for Pointer := 0 to 127 do
    if SingleByteIndexes[FIndex, Pointer] = CodePoint then
    begin
      Output.AppendChar(Chr(Pointer + $80));
      Exit(True);
    end;
  ErrorCodePoint := CodePoint;
  Result := False;
end;

function TUserDefinedEncoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
begin
  ErrorCodePoint := 0;
  if CodePoint < $80 then
    Output.AppendChar(Chr(CodePoint))
  else if (CodePoint >= $F780) and (CodePoint <= $F7FF) then
    Output.AppendChar(Chr(CodePoint - $F780 + $80))
  else
  begin
    ErrorCodePoint := CodePoint;
    Exit(False);
  end;
  Result := True;
end;

function CreateEncoder(Encoding: TTextEncoding): TTextEncoder;
begin
  Encoding := OutputEncoding(Encoding);
  case Encoding of
    TextEncodingUtf8:
      Result := TUtf8Encoder.Create(Encoding);
    TextEncodingXUserDefined:
      Result := TUserDefinedEncoder.Create(Encoding);
  else
    if IsSingleByteEncoding(Encoding) then
      Result := TSingleByteEncoder.Create(Encoding)
    else
      Result := CreateMultiByteEncoder(Encoding);
  end;
end;

{ The next scalar value of UTF-8 (or WTF-8) text: lone surrogates are
  U+FFFD. }
function NextScalarValue(const Text: string; var Index: SizeInt): LongWord; inline;
begin
  Result := NextCodePoint(Text, Index);
  if (Result >= $D800) and (Result <= $DFFF) then
    Result := $FFFD;
end;

function EncodeText(const Text: string; Encoding: TTextEncoding): string;
var
  Encoder: TTextEncoder;
  Output: TTextBuffer;
  Index, ReferenceIndex: SizeInt;
  ErrorCodePoint, Ignored: LongWord;
  Reference: string;
begin
  if (OutputEncoding(Encoding) = TextEncodingUtf8) or ((Encoding <> TextEncodingIso2022Jp) and IsAsciiText(Text)) then
    Exit(Text);
  Encoder := CreateEncoder(Encoding);
  Output := TTextBuffer.Create;
  try
    Index := 1;
    while Index <= Length(Text) do
      if not Encoder.Encode(NextScalarValue(Text, Index), Output, ErrorCodePoint) then
      begin
        { The reference goes through the encoder (all ASCII). }
        Reference := '&#' + IntToStr(ErrorCodePoint) + ';';
        for ReferenceIndex := 1 to Length(Reference) do
          Encoder.Encode(Ord(Reference[ReferenceIndex]), Output, Ignored);
      end;
    Encoder.Finish(Output);
    Result := Output.Text;
  finally
    Output.Free;
    Encoder.Free;
  end;
end;

function PercentEncodeAfterEncoding(Encoding: TTextEncoding; const Text: string; EncodeSet: TPercentEncodeSet;
  SpaceAsPlus: Boolean): string;
var
  Encoder: TTextEncoder;
  Output: TTextBuffer;
  Index: SizeInt;
  ErrorCodePoint: LongWord;
  Encoded: string;
begin
  if (OutputEncoding(Encoding) = TextEncodingUtf8) or ((Encoding <> TextEncodingIso2022Jp) and IsAsciiText(Text)) then
    Exit(PercentEncode(Text, EncodeSet, SpaceAsPlus));
  Encoder := CreateEncoder(Encoding);
  Output := TTextBuffer.Create;
  try
    Result := '';
    Index := 1;
    while Index <= Length(Text) do
      if not Encoder.Encode(NextScalarValue(Text, Index), Output, ErrorCodePoint) then
      begin
        Encoded := Output.Text;
        Output.Clear;
        Result := Result + PercentEncode(Encoded, EncodeSet, SpaceAsPlus) + '%26%23' +
          IntToStr(ErrorCodePoint) + '%3B';
      end;
    Encoder.Finish(Output);
    Result := Result + PercentEncode(Output.Text, EncodeSet, SpaceAsPlus);
  finally
    Output.Free;
    Encoder.Free;
  end;
end;

procedure CreateQueryEncoders;
var
  Encoding: TTextEncoding;
begin
  for Encoding := Low(TTextEncoding) to High(TTextEncoding) do
    QueryEncoders[Encoding] := TQueryPercentEncoder.Create(Encoding);
end;

procedure FreeQueryEncoders;
var
  Encoding: TTextEncoding;
begin
  for Encoding := Low(TTextEncoding) to High(TTextEncoding) do
    FreeAndNil(QueryEncoders[Encoding]);
end;

initialization
  CreateQueryEncoders;

finalization
  FreeQueryEncoders;

end.
