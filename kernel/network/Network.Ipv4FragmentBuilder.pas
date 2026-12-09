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
  Cutting an IPv4 datagram into fragments (RFC 791 3.2, RFC 1812
  5.2.6), as a router does with a datagram larger than the next link's
  MTU that does not say "don't fragment".

  The payload is cut into pieces of a multiple of eight bytes (but the
  last). The first fragment keeps the whole header with its options;
  the others carry only the options whose "copied" flag is set (padded
  to a multiple of four bytes). Every fragment has "more fragments" but
  the last - which keeps the flag if the datagram was itself a fragment
  with more after it - and its offset counts from the datagram's own.
  The header checksum is summed for each.

  Works on a whole datagram in a buffer and writes one fragment at a
  time into another, so the caller can put each in a packet of its own.
  Self-contained, so the host tests use it as it is.
}
unit Network.Ipv4FragmentBuilder;

{$mode objfpc}
{$pointermath on}

interface

const
  Ipv4FragmentBaseHeaderBytes = 20;
  Ipv4MaximumOptionBytes = 40;

type
  TIpv4FragmentPlan = record
    FirstHeaderBytes: LongWord;
    LaterHeaderBytes: LongWord;
    { The base header followed by the copied options. }
    LaterHeader: array[0..Ipv4FragmentBaseHeaderBytes + Ipv4MaximumOptionBytes - 1] of Byte;
    PayloadBytes: LongWord;
    FirstPieceBytes: LongWord;
    LaterPieceBytes: LongWord;
    FragmentCount: LongWord;
    { The datagram's own offset (bytes) and "more fragments". }
    BaseOffset: LongWord;
    MoreAfter: Boolean;
  end;

{ Plans the fragments of the datagram (Length bytes, header first) for
  Mtu. False if it cannot be cut (malformed, or an MTU too small for a
  header and eight bytes). }
function PlanIpv4Fragments(Datagram: PByte; Length, Mtu: LongWord; out Plan: TIpv4FragmentPlan): Boolean;
{ Writes fragment Index (from 0) into Output (room for the MTU);
  returns its length. }
function BuildIpv4Fragment(Datagram: PByte; constref Plan: TIpv4FragmentPlan; Index: LongWord;
  Output: PByte): LongWord;

implementation

uses
  Network.ByteOrder,
  Network.Checksums;

const
  OptionEndOfList = 0;
  OptionNoOperation = 1;
  OptionCopiedFlag = $80;
  FlagMoreFragments = $2000;
  FragmentOffsetMask = $1FFF;

{ Clears Count bytes (the kernel's run time cannot zero a record by
  itself). }
procedure ClearBytes(Target: Pointer; Count: SizeUInt);
var
  Position: SizeUInt;
begin
  Position := 0;
  while Position < Count do
  begin
    PByte(Target)[Position] := 0;
    Inc(Position);
  end;
end;

procedure CopyBytes(Source, Destination: PByte; Count: LongWord);
var
  Position: LongWord;
begin
  Position := 0;
  while Position < Count do
  begin
    Destination[Position] := Source[Position];
    Inc(Position);
  end;
end;

{ Fills Plan.LaterHeader with the base header and the copied options;
  False if the options are malformed. }
function GatherCopiedOptions(Datagram: PByte; HeaderLength: LongWord; var Plan: TIpv4FragmentPlan): Boolean;
var
  Position: LongWord;
  Output: LongWord;
  OptionLength: LongWord;
begin
  CopyBytes(Datagram, @Plan.LaterHeader[0], Ipv4FragmentBaseHeaderBytes);
  Position := Ipv4FragmentBaseHeaderBytes;
  Output := Ipv4FragmentBaseHeaderBytes;
  while Position < HeaderLength do
  begin
    if Datagram[Position] = OptionEndOfList then
      Break;
    if Datagram[Position] = OptionNoOperation then
    begin
      Inc(Position);
      Continue;
    end;
    if Position + 1 >= HeaderLength then
      Exit(False);
    OptionLength := Datagram[Position + 1];
    if (OptionLength < 2) or (Position + OptionLength > HeaderLength) then
      Exit(False);
    if (Datagram[Position] and OptionCopiedFlag) <> 0 then
    begin
      CopyBytes(Datagram + Position, @Plan.LaterHeader[Output], OptionLength);
      Output := Output + OptionLength;
    end;
    Position := Position + OptionLength;
  end;
  while (Output mod 4) <> 0 do
  begin
    Plan.LaterHeader[Output] := OptionEndOfList;
    Inc(Output);
  end;
  Plan.LaterHeaderBytes := Output;
  Plan.LaterHeader[0] := $40 or Byte(Output div 4);
  Result := True;
end;

function PlanIpv4Fragments(Datagram: PByte; Length, Mtu: LongWord; out Plan: TIpv4FragmentPlan): Boolean;
var
  HeaderLength: LongWord;
  Flags: Word;
  Rest: LongWord;
begin
  ClearBytes(@Plan, SizeOf(Plan));
  if Length < Ipv4FragmentBaseHeaderBytes then
    Exit(False);
  HeaderLength := LongWord(Datagram[0] and $0F) * 4;
  if (HeaderLength < Ipv4FragmentBaseHeaderBytes) or (HeaderLength > Length) then
    Exit(False);
  if not GatherCopiedOptions(Datagram, HeaderLength, Plan) then
    Exit(False);
  if (Mtu < HeaderLength + 8) or (Mtu < Plan.LaterHeaderBytes + 8) then
    Exit(False);
  Flags := ReadBigEndian16(Datagram + 6);
  Plan.FirstHeaderBytes := HeaderLength;
  Plan.PayloadBytes := Length - HeaderLength;
  Plan.BaseOffset := LongWord(Flags and FragmentOffsetMask) * 8;
  Plan.MoreAfter := (Flags and FlagMoreFragments) <> 0;
  Plan.FirstPieceBytes := ((Mtu - HeaderLength) div 8) * 8;
  Plan.LaterPieceBytes := ((Mtu - Plan.LaterHeaderBytes) div 8) * 8;
  if Plan.PayloadBytes <= Plan.FirstPieceBytes then
    Plan.FragmentCount := 1
  else
  begin
    Rest := Plan.PayloadBytes - Plan.FirstPieceBytes;
    Plan.FragmentCount := 1 + (Rest + Plan.LaterPieceBytes - 1) div Plan.LaterPieceBytes;
  end;
  Result := True;
end;

function BuildIpv4Fragment(Datagram: PByte; constref Plan: TIpv4FragmentPlan; Index: LongWord;
  Output: PByte): LongWord;
var
  Offset: LongWord;
  Piece: LongWord;
  HeaderBytes: LongWord;
  Flags: Word;
begin
  if Index = 0 then
  begin
    Offset := 0;
    Piece := Plan.FirstPieceBytes;
    HeaderBytes := Plan.FirstHeaderBytes;
    CopyBytes(Datagram, Output, HeaderBytes);
  end
  else
  begin
    Offset := Plan.FirstPieceBytes + (Index - 1) * Plan.LaterPieceBytes;
    Piece := Plan.LaterPieceBytes;
    HeaderBytes := Plan.LaterHeaderBytes;
    CopyBytes(@Plan.LaterHeader[0], Output, HeaderBytes);
  end;
  if Offset + Piece > Plan.PayloadBytes then
    Piece := Plan.PayloadBytes - Offset;
  CopyBytes(Datagram + Plan.FirstHeaderBytes + Offset, Output + HeaderBytes, Piece);
  Result := HeaderBytes + Piece;
  WriteBigEndian16(Output + 2, Word(Result));
  Flags := (ReadBigEndian16(Datagram + 6) and not (FlagMoreFragments or FragmentOffsetMask)) or
    Word(((Plan.BaseOffset + Offset) div 8) and FragmentOffsetMask);
  if (Index + 1 < Plan.FragmentCount) or Plan.MoreAfter then
    Flags := Flags or FlagMoreFragments;
  WriteBigEndian16(Output + 6, Flags);
  WriteBigEndian16(Output + 10, 0);
  WriteBigEndian16(Output + 10, InternetChecksum(Output, HeaderBytes));
end;

end.
