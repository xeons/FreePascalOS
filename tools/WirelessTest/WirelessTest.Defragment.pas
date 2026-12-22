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
  Wireless.Defragment on the host: fragments put together, and the
  receiver's checks mac80211 makes (group-addressed fragments, a
  fragment that follows nothing, packet numbers out of step, mixed keys,
  protected and unprotected fragments mixed, the 2-second lifetime, the
  buffer's end).
}
unit WirelessTest.Defragment;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestDefragment;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  Wireless.Defragment;

var
  Cache: TFragmentCache;

{ A QoS data frame from the AP (From DS) of TID Tid, sequence Sequence,
  fragment Number, with an 8-byte CCMP header of packet number Pn when
  Protect, Body bytes of value Fill, and 8 bytes of MIC after them. }
function MakeFragment(Frame: PByte; Sequence: Word; Number: Byte; More, Protect: Boolean; Pn: QWord; Tid: Byte;
  Fill: Byte; Body: Integer): Integer;
var
  Index: Integer;
begin
  FillChar(Frame^, 64 + Body, 0);
  Frame[0] := $88;
  Frame[1] := $02;
  if More then
    Frame[1] := Frame[1] or $04;
  if Protect then
    Frame[1] := Frame[1] or $40;
  for Index := 0 to 5 do
  begin
    Frame[4 + Index] := $10 + Index;
    Frame[10 + Index] := $20 + Index;
    Frame[16 + Index] := $20 + Index;
  end;
  Frame[22] := Byte((Sequence shl 4) or Number);
  Frame[23] := Byte(Sequence shr 4);
  Frame[24] := Tid;
  Result := 26;
  if Protect then
  begin
    Frame[26] := Byte(Pn);
    Frame[27] := Byte(Pn shr 8);
    Frame[29] := $20;
    Frame[30] := Byte(Pn shr 16);
    Frame[31] := Byte(Pn shr 24);
    Frame[32] := Byte(Pn shr 32);
    Frame[33] := Byte(Pn shr 40);
    Result := 34;
  end;
  FillChar(Frame[Result], Body, Fill);
  Inc(Result, Body);
  if Protect then
    Inc(Result, 8);
end;

function Info(Protect: Boolean; Pn: QWord; Generation: Int64): TFragmentInfo;
begin
  Result.Protected := Protect;
  Result.HasPacketNumber := Protect;
  Result.PacketNumber := Pn;
  Result.KeyGeneration := Generation;
  if Protect then
  begin
    Result.SecurityHeaderBytes := 8;
    Result.TrailerBytes := 8;
  end
  else
  begin
    Result.SecurityHeaderBytes := 0;
    Result.TrailerBytes := 0;
  end;
end;

function Offer(Sequence: Word; Number: Byte; More, Protect: Boolean; Pn: QWord; Fill: Byte; Body: Integer;
  Now: QWord; out Whole: PByte; out WholeLength: Integer; Generation: Int64 = 1; Tid: Byte = 0): TFragmentVerdict;
var
  Frame: array[0..2999] of Byte;
  Length: Integer;
  WholeProtected: Boolean;
begin
  Length := MakeFragment(@Frame[0], Sequence, Number, More, Protect, Pn, Tid, Fill, Body);
  Result := Defragment(Cache, @Frame[0], Length, Info(Protect, Pn, Generation), Now, Whole, WholeLength,
    WholeProtected);
end;

procedure TestDefragment;
var
  Frame: array[0..255] of Byte;
  Whole: PByte;
  WholeLength, Length, Index: Integer;
  WholeProtected, Right: Boolean;
begin
  ResetFragmentCache(Cache);
  { Not a fragment. }
  Length := MakeFragment(@Frame[0], 5, 0, False, True, 10, 0, $AA, 20);
  Check(not IsFragment(@Frame[0]) and (Defragment(Cache, @Frame[0], Length, Info(True, 10, 1), 0, Whole, WholeLength,
    WholeProtected) = FragmentNone), 'a whole frame is not a fragment');
  { Three protected fragments with packet numbers 20, 21, 22. }
  Check(Offer(7, 0, True, True, 20, $11, 100, 1000, Whole, WholeLength) = FragmentHeld, 'the first fragment is kept');
  Check(Offer(7, 1, True, True, 21, $22, 100, 1001, Whole, WholeLength) = FragmentHeld, 'the second follows it');
  Check(Offer(7, 2, False, True, 22, $33, 50, 1002, Whole, WholeLength) = FragmentComplete, 'the last completes it');
  Check(WholeLength = 26 + 250, 'the whole frame: the header and the three bodies, no CCMP headers or MICs');
  Right := (Whole[1] = $02) and ((Whole[22] and $0F) = 0) and (Whole[22] shr 4 = 7);
  for Index := 0 to 99 do
    Right := Right and (Whole[26 + Index] = $11) and (Whole[126 + Index] = $22);
  for Index := 0 to 49 do
    Right := Right and (Whole[226 + Index] = $33);
  Check(Right, 'the whole frame: More Fragments, Protected and the fragment number cleared, the bodies in order');
  { Packet numbers out of step: 30, then 32. }
  Check(Offer(8, 0, True, True, 30, 1, 10, 2000, Whole, WholeLength) = FragmentHeld, 'another frame begins');
  Check(Offer(8, 1, True, True, 32, 1, 10, 2000, Whole, WholeLength) = FragmentDropped,
    'a fragment whose packet number skips one is refused');
  Check(Offer(8, 1, True, True, 31, 1, 10, 2000, Whole, WholeLength) = FragmentHeld, 'the right one is still taken');
  { Another key. }
  Check(Offer(8, 2, False, True, 32, 1, 10, 2000, Whole, WholeLength, 2) = FragmentDropped,
    'a fragment decrypted with another key is refused');
  { Unprotected after protected. }
  Check(Offer(8, 2, False, False, 0, 1, 10, 2000, Whole, WholeLength) = FragmentDropped,
    'an unprotected fragment of a protected frame is refused');
  { A fragment that follows nothing. }
  Check(Offer(9, 1, False, True, 41, 1, 10, 2000, Whole, WholeLength) = FragmentDropped,
    'a fragment without its first is refused');
  Check(Offer(8, 3, False, True, 33, 1, 10, 2000, Whole, WholeLength) = FragmentDropped,
    'a fragment that skips one is refused');
  { Group-addressed. }
  Length := MakeFragment(@Frame[0], 10, 0, True, False, 0, 0, 1, 10);
  Frame[4] := $FF;
  Check(Defragment(Cache, @Frame[0], Length, Info(False, 0, 1), 3000, Whole, WholeLength, WholeProtected) =
    FragmentDropped, 'a group-addressed fragment is refused');
  { The lifetime. }
  Check(Offer(11, 0, True, False, 0, 1, 10, 5000, Whole, WholeLength) = FragmentHeld, 'an unprotected first fragment');
  Check(Offer(11, 1, False, False, 0, 1, 10, 7001, Whole, WholeLength) = FragmentDropped,
    'its next fragment more than 2 seconds later is refused');
  { Unprotected frames go together too; TIDs are kept apart. }
  Check(Offer(12, 0, True, False, 0, 1, 10, 8000, Whole, WholeLength, 1, 0) = FragmentHeld, 'TID 0 begins');
  Check(Offer(12, 0, True, False, 0, 2, 10, 8000, Whole, WholeLength, 1, 5) = FragmentHeld,
    'TID 5 with the same sequence number begins');
  Check((Offer(12, 1, False, False, 0, 3, 10, 8000, Whole, WholeLength, 1, 0) = FragmentComplete) and
    (WholeLength = 46) and (Whole[26] = 1) and (Whole[36] = 3), 'TID 0''s frame completes with its own fragments');
  { The buffer's end. }
  Check(Offer(13, 0, True, False, 0, 1, 2000, 9000, Whole, WholeLength) = FragmentHeld, 'a long first fragment');
  Check(Offer(13, 1, False, False, 0, 1, 2000, 9000, Whole, WholeLength) = FragmentDropped,
    'a frame longer than the buffer is refused');
  { Four frames at a time: a fifth pushes out the oldest. }
  ResetFragmentCache(Cache);
  for Index := 0 to 4 do
    Offer(20 + Index, 0, True, False, 0, 1, 10, 10000, Whole, WholeLength);
  Check(Offer(20, 1, False, False, 0, 1, 10, 10000, Whole, WholeLength) = FragmentDropped,
    'the oldest of five frames begun was given up');
  Check(Offer(24, 1, False, False, 0, 1, 10, 10000, Whole, WholeLength) = FragmentComplete, 'the newest completes');
end;

end.
