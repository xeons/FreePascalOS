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
  Updating an Internet checksum for a changed field without summing the
  data again (RFC 1624, equation 3): HC' = ~(~HC + ~m + m'), where m is
  the old 16-bit word and m' the new one. Address translation changes
  an address (two words, which also count in the UDP and TCP
  pseudo-header) and a port or ICMP identifier (one word), and the
  forwarder lowers the time to live; each is one or two such steps.

  Fields are big-endian, as on the wire. A UDP checksum of 0 means
  "none" (RFC 768): it stays 0, and a computed 0 is sent as $FFFF.
  Self-contained, so the host tests use it as it is.
}
unit Network.ChecksumAdjustment;

{$mode objfpc}
{$pointermath on}

interface

{ The checksum after a 16-bit word of the data went from OldValue to
  NewValue. }
function AdjustChecksum(Checksum, OldValue, NewValue: Word): Word;
{ The same for a 32-bit value (an IPv4 address: two words). }
function AdjustChecksumForLongWord(Checksum: Word; OldValue, NewValue: LongWord): Word;
{ The checksum field at Field (big-endian) for a changed word or
  address. }
procedure AdjustChecksumField(Field: PByte; OldValue, NewValue: Word);
procedure AdjustChecksumFieldForAddress(Field: PByte; OldAddress, NewAddress: LongWord);
{ As the two above, for a UDP checksum field: 0 (no checksum) stays 0,
  and a result of 0 is written as $FFFF. }
procedure AdjustUdpChecksumField(Field: PByte; OldValue, NewValue: Word);
procedure AdjustUdpChecksumFieldForAddress(Field: PByte; OldAddress, NewAddress: LongWord);

implementation

function ReadField(Field: PByte): Word;
begin
  Result := (Word(Field[0]) shl 8) or Field[1];
end;

procedure WriteField(Field: PByte; Value: Word);
begin
  Field[0] := Byte(Value shr 8);
  Field[1] := Byte(Value);
end;

function AdjustChecksum(Checksum, OldValue, NewValue: Word): Word;
var
  Sum: LongWord;
begin
  Sum := LongWord(Word(not Checksum)) + LongWord(Word(not OldValue)) + NewValue;
  while (Sum shr 16) <> 0 do
    Sum := (Sum and $FFFF) + (Sum shr 16);
  Result := Word(not Sum);
end;

function AdjustChecksumForLongWord(Checksum: Word; OldValue, NewValue: LongWord): Word;
begin
  Result := AdjustChecksum(Checksum, Word(OldValue shr 16), Word(NewValue shr 16));
  Result := AdjustChecksum(Result, Word(OldValue), Word(NewValue));
end;

procedure AdjustChecksumField(Field: PByte; OldValue, NewValue: Word);
begin
  WriteField(Field, AdjustChecksum(ReadField(Field), OldValue, NewValue));
end;

procedure AdjustChecksumFieldForAddress(Field: PByte; OldAddress, NewAddress: LongWord);
begin
  WriteField(Field, AdjustChecksumForLongWord(ReadField(Field), OldAddress, NewAddress));
end;

procedure AdjustUdpChecksumField(Field: PByte; OldValue, NewValue: Word);
var
  Checksum: Word;
begin
  Checksum := ReadField(Field);
  if Checksum = 0 then
    Exit;
  Checksum := AdjustChecksum(Checksum, OldValue, NewValue);
  if Checksum = 0 then
    Checksum := $FFFF;
  WriteField(Field, Checksum);
end;

procedure AdjustUdpChecksumFieldForAddress(Field: PByte; OldAddress, NewAddress: LongWord);
var
  Checksum: Word;
begin
  Checksum := ReadField(Field);
  if Checksum = 0 then
    Exit;
  Checksum := AdjustChecksumForLongWord(Checksum, OldAddress, NewAddress);
  if Checksum = 0 then
    Checksum := $FFFF;
  WriteField(Field, Checksum);
end;

end.
