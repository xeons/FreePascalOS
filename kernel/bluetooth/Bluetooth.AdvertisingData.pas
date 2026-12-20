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
  What a device says of itself while it is being looked for: the
  extended inquiry response of a BR/EDR device and the advertising data
  of an LE one, both a list of length, type, data (Core Supplement part
  A). The name, the appearance, the class of device and whether it
  offers HID (1812h, 1124h) or audio (110Bh, 111Eh) services. No state:
  the host tests check it.
}
unit Bluetooth.AdvertisingData;

{$mode objfpc}
{$pointermath on}

interface

const
  AdvertisedNameLength = 64;

type
  TAdvertisedInfo = record
    Name: array[0..AdvertisedNameLength - 1] of Char;
    HasName: Boolean;
    CompleteName: Boolean;
    Flags: Byte;
    HasFlags: Boolean;
    Appearance: Word;
    HasAppearance: Boolean;
    ClassOfDevice: LongWord;
    HasClassOfDevice: Boolean;
    OffersHid: Boolean;
    OffersAudio: Boolean;
  end;

{ Reads the list; a cut-short entry ends it (what came before counts). }
procedure ParseAdvertisingData(Data: PByte; Length: LongWord; out Info: TAdvertisedInfo);

implementation

uses
  Runtime.Memory;

const
  TypeFlags = $01;
  TypeIncomplete16 = $02;
  TypeComplete16 = $03;
  TypeShortName = $08;
  TypeCompleteName = $09;
  TypeClassOfDevice = $0D;
  TypeAppearance = $19;

procedure TakeUuids(Data: PByte; Length: LongWord; var Info: TAdvertisedInfo);
var
  Offset: LongWord;
  Uuid: Word;
begin
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    Uuid := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
    case Uuid of
      $1812, $1124:
        Info.OffersHid := True;
      $110B, $110D, $111E:
        Info.OffersAudio := True;
    end;
    Inc(Offset, 2);
  end;
end;

procedure ParseAdvertisingData(Data: PByte; Length: LongWord; out Info: TAdvertisedInfo);
var
  Offset, EntryLength, Index, Count: LongWord;
  EntryType: Byte;
begin
  ZeroMemory(@Info, SizeOf(Info));
  Offset := 0;
  while Offset < Length do
  begin
    EntryLength := Data[Offset];
    if EntryLength = 0 then
      Break;
    if Offset + 1 + EntryLength > Length then
      Break;
    EntryType := Data[Offset + 1];
    case EntryType of
      TypeFlags:
        if EntryLength >= 2 then
        begin
          Info.Flags := Data[Offset + 2];
          Info.HasFlags := True;
        end;
      TypeIncomplete16, TypeComplete16:
        TakeUuids(@Data[Offset + 2], EntryLength - 1, Info);
      TypeShortName, TypeCompleteName:
        if not Info.CompleteName then
        begin
          Count := EntryLength - 1;
          if Count > AdvertisedNameLength - 1 then
            Count := AdvertisedNameLength - 1;
          Index := 0;
          while Index < Count do
          begin
            Info.Name[Index] := Char(Data[Offset + 2 + Index]);
            Inc(Index);
          end;
          Info.Name[Count] := #0;
          Info.HasName := Count > 0;
          Info.CompleteName := EntryType = TypeCompleteName;
        end;
      TypeClassOfDevice:
        if EntryLength >= 4 then
        begin
          Info.ClassOfDevice := Data[Offset + 2] or (LongWord(Data[Offset + 3]) shl 8) or
            (LongWord(Data[Offset + 4]) shl 16);
          Info.HasClassOfDevice := True;
        end;
      TypeAppearance:
        if EntryLength >= 3 then
        begin
          Info.Appearance := Data[Offset + 2] or (Word(Data[Offset + 3]) shl 8);
          Info.HasAppearance := True;
        end;
    end;
    Inc(Offset, 1 + EntryLength);
  end;
end;

end.
