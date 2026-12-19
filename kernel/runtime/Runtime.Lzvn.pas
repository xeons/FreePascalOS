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

  Translated from lzvn_decode_base.c of Apple's reference LZFSE
  (https://github.com/lzfse/lzfse), under this licence:

  Copyright (c) 2015-2016, Apple Inc. All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions are
  met:

  1.  Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.

  2.  Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.

  3.  Neither the name of the copyright holder(s) nor the names of any
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
  PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  LZVN decoding, from one buffer into another: the compression of small
  files of HFS+ and APFS (decmpfs types 7 and 8) and of LZFSE's "bvxn"
  blocks.

  An LZVN stream is a series of opcodes, each a literal (bytes copied
  from the stream), a match (bytes copied from earlier output, Distance
  back) or both, ended by the end-of-stream opcode ($06 and seven more
  bytes). Unlike the reference decoder this one decodes in one go into
  a buffer that must hold the whole output; every length and distance
  is checked against both buffers.
}
unit Runtime.Lzvn;

{$mode objfpc}
{$pointermath on}

interface

{ Decodes the LZVN stream at Source (SourceLength bytes) into
  Destination (Capacity bytes), which already holds Start bytes of
  earlier output that matches may refer back to (an LZFSE stream's
  earlier blocks). Distance is the match distance carried between the
  opcodes (and between the calls of one LZFSE stream): 0 at the start.
  OutputLength is the end of the output (Start and what was added).
  False on damaged data, or output that does not fit; reaching the end
  of the source without the end-of-stream opcode is damage too, unless
  AllowUnterminated (LZFSE blocks end where their sizes say). }
function DecodeLzvn(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  Start: PtrUInt; var Distance: PtrUInt; AllowUnterminated: Boolean; out OutputLength: PtrUInt): Boolean;

implementation

type
  TOpcodeKind = (
    OpcodeSmallDistance,
    OpcodeMediumDistance,
    OpcodeLargeDistance,
    OpcodePreviousDistance,
    OpcodeSmallLiteral,
    OpcodeLargeLiteral,
    OpcodeSmallMatch,
    OpcodeLargeMatch,
    OpcodeNothing,
    OpcodeEndOfStream,
    OpcodeUndefined
  );

{ The reference decoder's jump table, as rules: rows of eight opcodes. }
function KindOf(Opcode: Byte): TOpcodeKind;
var
  Row, Column: Byte;
begin
  Row := Opcode shr 3;
  Column := Opcode and 7;
  case Row of
    14, 15, 26, 27:
      Exit(OpcodeUndefined);
    20..23:
      Exit(OpcodeMediumDistance);
    28, 29:
      if Opcode = $E0 then
        Exit(OpcodeLargeLiteral)
      else
        Exit(OpcodeSmallLiteral);
    30, 31:
      if Opcode = $F0 then
        Exit(OpcodeLargeMatch)
      else
        Exit(OpcodeSmallMatch);
  end;
  if Column = 7 then
    Exit(OpcodeLargeDistance);
  if Column <> 6 then
    Exit(OpcodeSmallDistance);
  case Row of
    0: Result := OpcodeEndOfStream;
    1, 2: Result := OpcodeNothing;
    3..7: Result := OpcodeUndefined;
  else
    Result := OpcodePreviousDistance;
  end;
end;

function DecodeLzvn(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  Start: PtrUInt; var Distance: PtrUInt; AllowUnterminated: Boolean; out OutputLength: PtrUInt): Boolean;
var
  SourcePosition: PtrUInt;
  Output: PtrUInt;
  Opcode: Byte;
  OpcodeLength: PtrUInt;
  LiteralLength, MatchLength: PtrUInt;
  Index: PtrUInt;
  HasMatch: Boolean;
  Next: Word;
begin
  SourcePosition := 0;
  Output := Start;
  OutputLength := Output;
  Result := False;
  while SourcePosition < SourceLength do
  begin
    Opcode := Source[SourcePosition];
    LiteralLength := 0;
    MatchLength := 0;
    HasMatch := True;
    case KindOf(Opcode) of
      OpcodeSmallDistance:
        begin
          OpcodeLength := 2;
          LiteralLength := (Opcode shr 6) and 3;
          MatchLength := ((Opcode shr 3) and 7) + 3;
          if SourcePosition + OpcodeLength > SourceLength then
            Exit;
          Distance := (PtrUInt(Opcode and 7) shl 8) or Source[SourcePosition + 1];
        end;
      OpcodeMediumDistance:
        begin
          OpcodeLength := 3;
          LiteralLength := (Opcode shr 3) and 3;
          if SourcePosition + OpcodeLength > SourceLength then
            Exit;
          Next := Source[SourcePosition + 1] or (Word(Source[SourcePosition + 2]) shl 8);
          MatchLength := ((PtrUInt(Opcode and 7) shl 2) or (Next and 3)) + 3;
          Distance := Next shr 2;
        end;
      OpcodeLargeDistance:
        begin
          OpcodeLength := 3;
          LiteralLength := (Opcode shr 6) and 3;
          MatchLength := ((Opcode shr 3) and 7) + 3;
          if SourcePosition + OpcodeLength > SourceLength then
            Exit;
          Distance := Source[SourcePosition + 1] or (PtrUInt(Source[SourcePosition + 2]) shl 8);
        end;
      OpcodePreviousDistance:
        begin
          OpcodeLength := 1;
          LiteralLength := (Opcode shr 6) and 3;
          MatchLength := ((Opcode shr 3) and 7) + 3;
        end;
      OpcodeSmallLiteral:
        begin
          OpcodeLength := 1;
          LiteralLength := Opcode and $F;
          HasMatch := False;
        end;
      OpcodeLargeLiteral:
        begin
          OpcodeLength := 2;
          if SourcePosition + OpcodeLength > SourceLength then
            Exit;
          LiteralLength := PtrUInt(Source[SourcePosition + 1]) + 16;
          HasMatch := False;
        end;
      OpcodeSmallMatch:
        begin
          OpcodeLength := 1;
          MatchLength := Opcode and $F;
        end;
      OpcodeLargeMatch:
        begin
          OpcodeLength := 2;
          if SourcePosition + OpcodeLength > SourceLength then
            Exit;
          MatchLength := PtrUInt(Source[SourcePosition + 1]) + 16;
        end;
      OpcodeNothing:
        begin
          Inc(SourcePosition);
          Continue;
        end;
      OpcodeEndOfStream:
        begin
          if SourcePosition + 8 > SourceLength then
            Exit;
          OutputLength := Output;
          Exit(True);
        end;
    else
      Exit;
    end;
    Inc(SourcePosition, OpcodeLength);
    if (SourcePosition + LiteralLength > SourceLength) or (Output + LiteralLength > Capacity) then
      Exit;
    for Index := 1 to LiteralLength do
    begin
      Destination[Output] := Source[SourcePosition];
      Inc(Output);
      Inc(SourcePosition);
    end;
    if HasMatch and (MatchLength > 0) then
    begin
      if (Distance = 0) or (Distance > Output) or (Output + MatchLength > Capacity) then
        Exit;
      for Index := 1 to MatchLength do
      begin
        Destination[Output] := Destination[Output - Distance];
        Inc(Output);
      end;
    end;
    OutputLength := Output;
  end;
  OutputLength := Output;
  Result := AllowUnterminated;
end;

end.
