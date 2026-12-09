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
  The RSN element (802.11-2020 9.4.2.24) and RSN extension element
  (9.4.2.241): building the one a station puts in its association
  request and EAPOL message 2 (one pairwise cipher, one AKM, its
  management frame protection bits, a PMKID when it resumes a cached
  PMKSA, the group management cipher), and reading an access point's.
}
unit Wpa.RsnElements;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Wpa.Keys;

const
  RsnCapabilityMfpRequired = $0040;
  RsnCapabilityMfpCapable = $0080;
  RsnExtensionHashToElement = $20;

type
  TRsnElement = record
    Valid: Boolean;
    GroupCipher: LongWord;
    { Bit n for suite 00-0F-AC:n. }
    PairwiseCiphers: LongWord;
    KeyManagement: LongWord;
    Capabilities: Word;
    PmkidCount: Integer;
    FirstPmkid: TPmkid;
    GroupManagementCipher: LongWord;
  end;

  TRsnRequest = record
    GroupCipher: LongWord;
    PairwiseCipher: LongWord;
    Akm: LongWord;
    Capabilities: Word;
    HasPmkid: Boolean;
    Pmkid: TPmkid;
    { 0: none (only with MFP). }
    GroupManagementCipher: LongWord;
  end;

{ Writes an RSN element (identifier first); returns its length. }
function BuildRsnElement(const Request: TRsnRequest; Output: PByte): Integer;
{ An RSN element for an access point offering several AKMs. }
function BuildAccessPointRsnElement(GroupCipher, PairwiseCipher: LongWord; const Akms: array of LongWord;
  Capabilities: Word; Output: PByte; GroupManagementCipher: LongWord = CipherBipCmac128): Integer;
{ The RSN extension with hash-to-element (SAE H2E). }
function BuildRsnExtension(HashToElement: Boolean; Output: PByte): Integer;
{ Element points at the identifier (48). }
function ParseRsnElement(Element: PByte; Length: Integer): TRsnElement;
{ The first element of Identifier in Elements; nil if none. }
function FindElement(Elements: PByte; Length: Integer; Identifier: Byte; Extension: Integer = -1): PByte;

implementation

const
  RsnOui: array[0..2] of Byte = ($00, $0F, $AC);

function PutSuite(Output: PByte; Suite: LongWord): Integer;
begin
  Move(RsnOui[0], Output^, 3);
  Output[3] := Suite;
  Result := 4;
end;

function BuildRsnElement(const Request: TRsnRequest; Output: PByte): Integer;
var
  Position: Integer;
begin
  Output[0] := 48;
  Output[2] := 1;
  Output[3] := 0;
  Position := 4;
  Inc(Position, PutSuite(Output + Position, Request.GroupCipher));
  Output[Position] := 1;
  Output[Position + 1] := 0;
  Inc(Position, 2);
  Inc(Position, PutSuite(Output + Position, Request.PairwiseCipher));
  Output[Position] := 1;
  Output[Position + 1] := 0;
  Inc(Position, 2);
  Inc(Position, PutSuite(Output + Position, Request.Akm));
  Output[Position] := Request.Capabilities and $FF;
  Output[Position + 1] := Request.Capabilities shr 8;
  Inc(Position, 2);
  if Request.HasPmkid or (Request.GroupManagementCipher <> 0) then
  begin
    if Request.HasPmkid then
    begin
      Output[Position] := 1;
      Output[Position + 1] := 0;
      Move(Request.Pmkid[0], Output[Position + 2], 16);
      Inc(Position, 18);
    end
    else
    begin
      Output[Position] := 0;
      Output[Position + 1] := 0;
      Inc(Position, 2);
    end;
    if Request.GroupManagementCipher <> 0 then
      Inc(Position, PutSuite(Output + Position, Request.GroupManagementCipher));
  end;
  Output[1] := Position - 2;
  Result := Position;
end;

function BuildAccessPointRsnElement(GroupCipher, PairwiseCipher: LongWord; const Akms: array of LongWord;
  Capabilities: Word; Output: PByte; GroupManagementCipher: LongWord): Integer;
var
  Position, Index: Integer;
begin
  Output[0] := 48;
  Output[2] := 1;
  Output[3] := 0;
  Position := 4;
  Inc(Position, PutSuite(Output + Position, GroupCipher));
  Output[Position] := 1;
  Output[Position + 1] := 0;
  Inc(Position, 2);
  Inc(Position, PutSuite(Output + Position, PairwiseCipher));
  Output[Position] := Length(Akms);
  Output[Position + 1] := 0;
  Inc(Position, 2);
  for Index := 0 to High(Akms) do
    Inc(Position, PutSuite(Output + Position, Akms[Index]));
  Output[Position] := Capabilities and $FF;
  Output[Position + 1] := Capabilities shr 8;
  Inc(Position, 2);
  if (Capabilities and RsnCapabilityMfpCapable) <> 0 then
  begin
    Output[Position] := 0;
    Output[Position + 1] := 0;
    Inc(Position, 2);
    Inc(Position, PutSuite(Output + Position, GroupManagementCipher));
  end;
  Output[1] := Position - 2;
  Result := Position;
end;

function BuildRsnExtension(HashToElement: Boolean; Output: PByte): Integer;
begin
  Output[0] := 244;
  Output[1] := 1;
  Output[2] := 0;
  if HashToElement then
    Output[2] := RsnExtensionHashToElement;
  Result := 3;
end;

function SuiteBit(Suite: PByte): LongWord;
begin
  if (Suite[0] = RsnOui[0]) and (Suite[1] = RsnOui[1]) and (Suite[2] = RsnOui[2]) and (Suite[3] < 32) then
    Result := LongWord(1) shl Suite[3]
  else
    Result := 0;
end;

function ParseRsnElement(Element: PByte; Length: Integer): TRsnElement;
var
  Body: PByte;
  Remaining, Count, Index: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (Element = nil) or (Length < 4) or (Element[0] <> 48) or (Element[1] + 2 > Length) then
    Exit;
  Body := Element + 4;
  Remaining := Element[1] - 2;
  Result.GroupCipher := CipherCcmp128;
  Result.PairwiseCiphers := LongWord(1) shl CipherCcmp128;
  Result.KeyManagement := LongWord(1) shl 1;
  Result.Valid := True;
  if Remaining < 4 then
    Exit;
  Result.GroupCipher := Body[3];
  Inc(Body, 4);
  Dec(Remaining, 4);
  if Remaining < 2 then
    Exit;
  Count := Body[0] or (Body[1] shl 8);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < Count * 4 then
  begin
    Result.Valid := False;
    Exit;
  end;
  Result.PairwiseCiphers := 0;
  for Index := 0 to Count - 1 do
    Result.PairwiseCiphers := Result.PairwiseCiphers or SuiteBit(Body + 4 * Index);
  Inc(Body, Count * 4);
  Dec(Remaining, Count * 4);
  if Remaining < 2 then
    Exit;
  Count := Body[0] or (Body[1] shl 8);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < Count * 4 then
  begin
    Result.Valid := False;
    Exit;
  end;
  Result.KeyManagement := 0;
  for Index := 0 to Count - 1 do
    Result.KeyManagement := Result.KeyManagement or SuiteBit(Body + 4 * Index);
  Inc(Body, Count * 4);
  Dec(Remaining, Count * 4);
  if Remaining < 2 then
    Exit;
  Result.Capabilities := Body[0] or (Body[1] shl 8);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < 2 then
    Exit;
  Count := Body[0] or (Body[1] shl 8);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < Count * 16 then
  begin
    Result.Valid := False;
    Exit;
  end;
  Result.PmkidCount := Count;
  if Count > 0 then
    Move(Body^, Result.FirstPmkid[0], 16);
  Inc(Body, Count * 16);
  Dec(Remaining, Count * 16);
  if Remaining >= 4 then
    Result.GroupManagementCipher := Body[3];
end;

function FindElement(Elements: PByte; Length: Integer; Identifier: Byte; Extension: Integer): PByte;
var
  Position, ElementLength: Integer;
begin
  Position := 0;
  while Position + 2 <= Length do
  begin
    ElementLength := Elements[Position + 1];
    if Position + 2 + ElementLength > Length then
      Exit(nil);
    if (Elements[Position] = Identifier) and ((Extension < 0) or
      ((ElementLength >= 1) and (Elements[Position + 2] = Extension))) then
      Exit(Elements + Position);
    Inc(Position, 2 + ElementLength);
  end;
  Result := nil;
end;

end.
