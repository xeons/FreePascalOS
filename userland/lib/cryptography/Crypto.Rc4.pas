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
  The RC4 stream cipher.

  RC4 is broken as a security measure; it is here for reading old files
  that use it (PDF's standard security handler, revisions 2 to 4).
}
unit Crypto.Rc4;

{$mode objfpc}
{$pointermath on}

interface

type
  TRc4State = record
    Permutation: array[0..255] of Byte;
    First: Byte;
    Second: Byte;
  end;

{ Starts the cipher with KeyLength (1-256) bytes of key. }
procedure StartRc4(out State: TRc4State; Key: PByte; KeyLength: LongInt);
{ Encrypts or decrypts Count bytes (the same operation). }
procedure ApplyRc4(var State: TRc4State; Source, Destination: PByte; Count: SizeUInt);

implementation

procedure StartRc4(out State: TRc4State; Key: PByte; KeyLength: LongInt);
var
  Index, Mixed: LongInt;
  Swap: Byte;
begin
  for Index := 0 to 255 do
    State.Permutation[Index] := Index;
  State.First := 0;
  State.Second := 0;
  if KeyLength <= 0 then
    Exit;
  Mixed := 0;
  for Index := 0 to 255 do
  begin
    Mixed := (Mixed + State.Permutation[Index] + Key[Index mod KeyLength]) and 255;
    Swap := State.Permutation[Index];
    State.Permutation[Index] := State.Permutation[Mixed];
    State.Permutation[Mixed] := Swap;
  end;
end;

procedure ApplyRc4(var State: TRc4State; Source, Destination: PByte; Count: SizeUInt);
var
  Position: SizeUInt;
  First, Second, Swap: Byte;
begin
  First := State.First;
  Second := State.Second;
  Position := 0;
  while Position < Count do
  begin
    First := Byte(First + 1);
    Second := Byte(Second + State.Permutation[First]);
    Swap := State.Permutation[First];
    State.Permutation[First] := State.Permutation[Second];
    State.Permutation[Second] := Swap;
    Destination[Position] := Source[Position] xor
      State.Permutation[Byte(State.Permutation[First] + State.Permutation[Second])];
    Inc(Position);
  end;
  State.First := First;
  State.Second := Second;
end;

end.
