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
  The MQ arithmetic decoder shared by JBIG2 (ITU-T T.88, Annex E) and
  JPEG 2000 (ITU-T T.800, Annex C): binary decisions decoded in adaptive
  contexts, each context a probability state (an index into the Qe table)
  and the symbol it expects more often.

  A context is a byte: the state index times two plus the more probable
  symbol, so a table of contexts starts at zero (state 0, symbol 0).
  Reading past the end of the data gives 0xFF bytes, as the standards
  say a decoder must; the result is then junk but never a fault.
  Written from the standards' flow charts (INITDEC, BYTEIN, DECODE,
  RENORMD).
}
unit Pdf.ArithmeticDecoder;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

type
  TArithmeticDecoder = record
    Data: PByte;
    Position: SizeInt;
    Finish: SizeInt;
    C: LongWord;
    A: LongWord;
    CountDown: LongInt;
  end;

{ Starts decoding the bytes from Start up to Finish (just past the end). }
procedure StartArithmeticDecoder(out Decoder: TArithmeticDecoder; Data: PByte; Start, Finish: SizeInt);
{ One decision (0 or 1) in Context, which adapts. }
function DecodeArithmeticBit(var Decoder: TArithmeticDecoder; var Context: Byte): LongInt;

implementation

type
  TProbabilityState = record
    Qe: Word;
    NextMore: Byte;
    NextLess: Byte;
    Switch: Byte;
  end;

const
  States: array[0..46] of TProbabilityState = (
    (Qe: $5601; NextMore: 1; NextLess: 1; Switch: 1), (Qe: $3401; NextMore: 2; NextLess: 6; Switch: 0),
    (Qe: $1801; NextMore: 3; NextLess: 9; Switch: 0), (Qe: $0AC1; NextMore: 4; NextLess: 12; Switch: 0),
    (Qe: $0521; NextMore: 5; NextLess: 29; Switch: 0), (Qe: $0221; NextMore: 38; NextLess: 33; Switch: 0),
    (Qe: $5601; NextMore: 7; NextLess: 6; Switch: 1), (Qe: $5401; NextMore: 8; NextLess: 14; Switch: 0),
    (Qe: $4801; NextMore: 9; NextLess: 14; Switch: 0), (Qe: $3801; NextMore: 10; NextLess: 14; Switch: 0),
    (Qe: $3001; NextMore: 11; NextLess: 17; Switch: 0), (Qe: $2401; NextMore: 12; NextLess: 18; Switch: 0),
    (Qe: $1C01; NextMore: 13; NextLess: 20; Switch: 0), (Qe: $1601; NextMore: 29; NextLess: 21; Switch: 0),
    (Qe: $5601; NextMore: 15; NextLess: 14; Switch: 1), (Qe: $5401; NextMore: 16; NextLess: 14; Switch: 0),
    (Qe: $5101; NextMore: 17; NextLess: 15; Switch: 0), (Qe: $4801; NextMore: 18; NextLess: 16; Switch: 0),
    (Qe: $3801; NextMore: 19; NextLess: 17; Switch: 0), (Qe: $3401; NextMore: 20; NextLess: 18; Switch: 0),
    (Qe: $3001; NextMore: 21; NextLess: 19; Switch: 0), (Qe: $2801; NextMore: 22; NextLess: 19; Switch: 0),
    (Qe: $2401; NextMore: 23; NextLess: 20; Switch: 0), (Qe: $2201; NextMore: 24; NextLess: 21; Switch: 0),
    (Qe: $1C01; NextMore: 25; NextLess: 22; Switch: 0), (Qe: $1801; NextMore: 26; NextLess: 23; Switch: 0),
    (Qe: $1601; NextMore: 27; NextLess: 24; Switch: 0), (Qe: $1401; NextMore: 28; NextLess: 25; Switch: 0),
    (Qe: $1201; NextMore: 29; NextLess: 26; Switch: 0), (Qe: $1101; NextMore: 30; NextLess: 27; Switch: 0),
    (Qe: $0AC1; NextMore: 31; NextLess: 28; Switch: 0), (Qe: $09C1; NextMore: 32; NextLess: 29; Switch: 0),
    (Qe: $08A1; NextMore: 33; NextLess: 30; Switch: 0), (Qe: $0521; NextMore: 34; NextLess: 31; Switch: 0),
    (Qe: $0441; NextMore: 35; NextLess: 32; Switch: 0), (Qe: $02A1; NextMore: 36; NextLess: 33; Switch: 0),
    (Qe: $0221; NextMore: 37; NextLess: 34; Switch: 0), (Qe: $0141; NextMore: 38; NextLess: 35; Switch: 0),
    (Qe: $0111; NextMore: 39; NextLess: 36; Switch: 0), (Qe: $0085; NextMore: 40; NextLess: 37; Switch: 0),
    (Qe: $0049; NextMore: 41; NextLess: 38; Switch: 0), (Qe: $0025; NextMore: 42; NextLess: 39; Switch: 0),
    (Qe: $0015; NextMore: 43; NextLess: 40; Switch: 0), (Qe: $0009; NextMore: 44; NextLess: 41; Switch: 0),
    (Qe: $0005; NextMore: 45; NextLess: 42; Switch: 0), (Qe: $0001; NextMore: 45; NextLess: 43; Switch: 0),
    (Qe: $5601; NextMore: 46; NextLess: 46; Switch: 0));

function ByteAt(const Decoder: TArithmeticDecoder; Position: SizeInt): LongWord; inline;
begin
  if (Position >= 0) and (Position < Decoder.Finish) then
    Result := Decoder.Data[Position]
  else
    Result := $FF;
end;

procedure ReadNextByte(var Decoder: TArithmeticDecoder);
begin
  if ByteAt(Decoder, Decoder.Position) = $FF then
  begin
    if ByteAt(Decoder, Decoder.Position + 1) > $8F then
    begin
      Decoder.C := Decoder.C + $FF00;
      Decoder.CountDown := 8;
    end
    else
    begin
      Inc(Decoder.Position);
      Decoder.C := Decoder.C + (ByteAt(Decoder, Decoder.Position) shl 9);
      Decoder.CountDown := 7;
    end;
  end
  else
  begin
    Inc(Decoder.Position);
    Decoder.C := Decoder.C + (ByteAt(Decoder, Decoder.Position) shl 8);
    Decoder.CountDown := 8;
  end;
end;

procedure StartArithmeticDecoder(out Decoder: TArithmeticDecoder; Data: PByte; Start, Finish: SizeInt);
begin
  Decoder.Data := Data;
  Decoder.Position := Start;
  Decoder.Finish := Finish;
  Decoder.C := ByteAt(Decoder, Start) shl 16;
  ReadNextByte(Decoder);
  Decoder.C := Decoder.C shl 7;
  Dec(Decoder.CountDown, 7);
  Decoder.A := $8000;
end;

procedure Renormalize(var Decoder: TArithmeticDecoder); inline;
begin
  repeat
    if Decoder.CountDown = 0 then
      ReadNextByte(Decoder);
    Decoder.A := (Decoder.A shl 1) and $FFFF;
    Decoder.C := Decoder.C shl 1;
    Dec(Decoder.CountDown);
  until (Decoder.A and $8000) <> 0;
end;

function DecodeArithmeticBit(var Decoder: TArithmeticDecoder; var Context: Byte): LongInt;
var
  StateIndex, MoreProbable: LongInt;
  Qe: LongWord;

  function TakeLessProbable: LongInt;
  begin
    Result := 1 - MoreProbable;
    if States[StateIndex].Switch = 1 then
      MoreProbable := 1 - MoreProbable;
    StateIndex := States[StateIndex].NextLess;
  end;

  function TakeMoreProbable: LongInt;
  begin
    Result := MoreProbable;
    StateIndex := States[StateIndex].NextMore;
  end;

begin
  StateIndex := Context shr 1;
  if StateIndex > High(States) then
    StateIndex := 0;
  MoreProbable := Context and 1;
  Qe := States[StateIndex].Qe;
  Decoder.A := Decoder.A - Qe;
  if (Decoder.C shr 16) < Qe then
  begin
    if Decoder.A < Qe then
      Result := TakeMoreProbable
    else
      Result := TakeLessProbable;
    Decoder.A := Qe;
    Renormalize(Decoder);
  end
  else
  begin
    Decoder.C := Decoder.C - (Qe shl 16);
    if (Decoder.A and $8000) = 0 then
    begin
      if Decoder.A < Qe then
        Result := TakeLessProbable
      else
        Result := TakeMoreProbable;
      Renormalize(Decoder);
    end
    else
      Result := MoreProbable;
  end;
  Context := Byte((StateIndex shl 1) or MoreProbable);
end;

end.
