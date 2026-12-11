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
  The arithmetic integer decoding procedure of JBIG2 (ITU-T T.88,
  Annex A): a signed integer, or the out-of-band value, decoded as a
  sign, a prefix choosing one of six value ranges and the bits of the
  offset into that range, each decision in a context made of the
  decisions before it (512 contexts a procedure, IADH, IADW and so on).

  And the symbol ID procedure IAID (A.3): SBSYMCODELEN bits, each in a
  context made of the bits before it (2^SBSYMCODELEN contexts).
}
unit Pdf.Jbig2.IntegerDecoder;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.ArithmeticDecoder;

type
  TJbig2IntegerContexts = array[0..511] of Byte;

  TJbig2IdContexts = record
    CodeLength: LongInt;
    Contexts: TBytes;
  end;

const
  { Symbol codes are never longer: there are at most 2^20 symbols. }
  MostSymbolCodeLength = 20;

procedure ClearIntegerContexts(out Contexts: TJbig2IntegerContexts);
{ Decodes an integer; False if it is the out-of-band value. }
function DecodeInteger(var Decoder: TArithmeticDecoder; var Contexts: TJbig2IntegerContexts;
  out Value: Int64): Boolean;
{ Decodes an integer that may not be out of band (it is 0 then). }
function DecodeIntegerValue(var Decoder: TArithmeticDecoder; var Contexts: TJbig2IntegerContexts): Int64;

procedure StartIdContexts(out Contexts: TJbig2IdContexts; CodeLength: LongInt);
function DecodeId(var Decoder: TArithmeticDecoder; var Contexts: TJbig2IdContexts): LongWord;

{ The least L with 2^L >= Count (0 for Count <= 1). }
function CeilingLog2(Count: Int64): LongInt;

implementation

uses
  Pdf.Jbig2.Bitmaps;

procedure ClearIntegerContexts(out Contexts: TJbig2IntegerContexts);
begin
  FillChar(Contexts, SizeOf(Contexts), 0);
end;

function DecodeInteger(var Decoder: TArithmeticDecoder; var Contexts: TJbig2IntegerContexts;
  out Value: Int64): Boolean;
var
  Previous: LongInt;

  function NextBit: LongInt;
  begin
    Result := DecodeArithmeticBit(Decoder, Contexts[Previous]);
    if Previous < 256 then
      Previous := (Previous shl 1) or Result
    else
      Previous := (((Previous shl 1) or Result) and 511) or 256;
  end;

  function NextBits(Count: LongInt): Int64;
  var
    Index: LongInt;
  begin
    Result := 0;
    for Index := 1 to Count do
      Result := (Result shl 1) or NextBit;
  end;

var
  Sign: LongInt;
  Magnitude: Int64;
begin
  Previous := 1;
  Sign := NextBit;
  if NextBit = 0 then
    Magnitude := NextBits(2)
  else if NextBit = 0 then
    Magnitude := NextBits(4) + 4
  else if NextBit = 0 then
    Magnitude := NextBits(6) + 20
  else if NextBit = 0 then
    Magnitude := NextBits(8) + 84
  else if NextBit = 0 then
    Magnitude := NextBits(12) + 340
  else
    Magnitude := NextBits(32) + 4436;
  if Sign = 1 then
  begin
    if Magnitude = 0 then
    begin
      Value := 0;
      Exit(False);
    end;
    Value := -Magnitude;
  end
  else
    Value := Magnitude;
  Result := True;
end;

function DecodeIntegerValue(var Decoder: TArithmeticDecoder; var Contexts: TJbig2IntegerContexts): Int64;
begin
  if not DecodeInteger(Decoder, Contexts, Result) then
    Jbig2Fail('unexpected out-of-band value');
end;

procedure StartIdContexts(out Contexts: TJbig2IdContexts; CodeLength: LongInt);
begin
  if (CodeLength < 0) or (CodeLength > MostSymbolCodeLength) then
    Jbig2Fail('too many symbols');
  Contexts.CodeLength := CodeLength;
  Contexts.Contexts := nil;
  SetLength(Contexts.Contexts, LongWord(1) shl CodeLength);
end;

function DecodeId(var Decoder: TArithmeticDecoder; var Contexts: TJbig2IdContexts): LongWord;
var
  Previous: LongWord;
  Index: LongInt;
begin
  Previous := 1;
  for Index := 1 to Contexts.CodeLength do
    Previous := (Previous shl 1) or LongWord(DecodeArithmeticBit(Decoder, Contexts.Contexts[Previous]));
  Result := Previous - (LongWord(1) shl Contexts.CodeLength);
end;

function CeilingLog2(Count: Int64): LongInt;
begin
  Result := 0;
  while (Int64(1) shl Result) < Count do
    Inc(Result);
end;

end.
