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
  A double's two 32-bit halves, as fdlibm reads and builds them (its
  GET_HIGH_WORD, INSERT_WORDS and the like), for the Math ports
  (Js.MathTrigonometry, Js.MathExponential, Js.MathHyperbolic,
  Js.MathInverseTrigonometry, Js.MathRoots). The special results are
  given as constants: computing them (huge * huge, 0 / 0) would raise
  the processor's exceptions where they are not masked.
}
unit Js.FloatWords;

{$mode objfpc}
{$H+}
{$R-}
{$Q-}

interface

const
  PositiveInfinityBits = QWord($7FF0000000000000);
  NegativeInfinityBits = QWord($FFF0000000000000);
  QuietNaNBits = QWord($7FF8000000000000);

function HighWord(X: Double): LongWord; inline;
function LowWord(X: Double): LongWord; inline;
function SignedHighWord(X: Double): LongInt; inline;
function FromWords(High, Low: LongWord): Double; inline;
function WithHighWord(X: Double; High: LongWord): Double; inline;
function WithLowWord(X: Double; Low: LongWord): Double; inline;
function DoubleFromBits(Bits: QWord): Double; inline;
function PositiveInfinity: Double; inline;
function NegativeInfinity: Double; inline;
function NotANumber: Double; inline;

implementation

function HighWord(X: Double): LongWord;
begin
  Result := LongWord(PQWord(@X)^ shr 32);
end;

function LowWord(X: Double): LongWord;
begin
  Result := LongWord(PQWord(@X)^);
end;

function SignedHighWord(X: Double): LongInt;
begin
  Result := LongInt(LongWord(PQWord(@X)^ shr 32));
end;

function FromWords(High, Low: LongWord): Double;
var
  Bits: QWord;
begin
  Bits := (QWord(High) shl 32) or Low;
  Result := PDouble(@Bits)^;
end;

function WithHighWord(X: Double; High: LongWord): Double;
begin
  Result := FromWords(High, LowWord(X));
end;

function WithLowWord(X: Double; Low: LongWord): Double;
begin
  Result := FromWords(HighWord(X), Low);
end;

function DoubleFromBits(Bits: QWord): Double;
begin
  Result := PDouble(@Bits)^;
end;

function PositiveInfinity: Double;
begin
  Result := DoubleFromBits(PositiveInfinityBits);
end;

function NegativeInfinity: Double;
begin
  Result := DoubleFromBits(NegativeInfinityBits);
end;

function NotANumber: Double;
begin
  Result := DoubleFromBits(QuietNaNBits);
end;

end.
