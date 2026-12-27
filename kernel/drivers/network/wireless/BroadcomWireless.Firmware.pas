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
  brcmfmac's firmware files (Linux 7.3.7's brcmfmac/firmware.c and the
  SDIO table of sdio.c): the file base of a chip and revision
  (brcmf_sdio_fwnames, BRCMF_FW_ENTRY's "brcm/brcmfmac<name>-sdio"), the
  board's names tried first (brcm_alt_fw_path: "<base>.<board>.<ext>",
  the board the first root compatible with '/' made '-', or the node's
  brcm,board-type), and the NVRAM text made into what the chip takes
  (brcmf_fw_nvram_strip: comments, blank and malformed lines dropped,
  "key=value" entries NUL-separated, RAW1 entries dropped, macaddr
  dropped when the platform gives the address and its own added,
  boardrev=0xff added if missing, padded to 4 with at least one NUL and
  ended by the length token, ~(words) << 16 | words).

  The multi-device NVRAM forms (devpath and pcie/ prefixes, PCIe only)
  are not stripped further: an SDIO NVRAM has none.
}
unit BroadcomWireless.Firmware;

{$mode objfpc}

interface

const
  MaximumNvramBytes = 64000;
  FirmwareNameCapacity = 128;

type
  TFirmwareMapping = record
    Chip: LongWord;
    RevisionMask: LongWord;
    Name: PChar;
  end;

  TBroadcomFirmwareNames = record
    { "brcm/brcmfmac43455-sdio". }
    Base: array[0..FirmwareNameCapacity - 1] of Char;
    BoardCode: array[0..FirmwareNameCapacity - 1] of Char;
    Code: array[0..FirmwareNameCapacity - 1] of Char;
    BoardNvram: array[0..FirmwareNameCapacity - 1] of Char;
    Nvram: array[0..FirmwareNameCapacity - 1] of Char;
    BoardClm: array[0..FirmwareNameCapacity - 1] of Char;
    Clm: array[0..FirmwareNameCapacity - 1] of Char;
  end;

const
  { sdio.c's brcmf_sdio_fwnames. }
  SdioFirmwareMappingCount = 26;
  SdioFirmwareMappings: array[0..SdioFirmwareMappingCount - 1] of TFirmwareMapping = (
    (Chip: $A887; RevisionMask: $FFFFFFFF; Name: '43143'),
    (Chip: $4324; RevisionMask: $0000001F; Name: '43241b0'),
    (Chip: $4324; RevisionMask: $00000020; Name: '43241b4'),
    (Chip: $4324; RevisionMask: $FFFFFFC0; Name: '43241b5'),
    (Chip: $4329; RevisionMask: $FFFFFFFF; Name: '4329'),
    (Chip: $4330; RevisionMask: $FFFFFFFF; Name: '4330'),
    (Chip: $4334; RevisionMask: $FFFFFFFF; Name: '4334'),
    (Chip: $A94C; RevisionMask: $FFFFFFFF; Name: '43340'),
    (Chip: $A94D; RevisionMask: $FFFFFFFF; Name: '43340'),
    (Chip: $4335; RevisionMask: $FFFFFFFF; Name: '4335'),
    (Chip: $A962; RevisionMask: $FFFFFFFE; Name: '43362'),
    (Chip: $4339; RevisionMask: $FFFFFFFF; Name: '4339'),
    (Chip: $A9A6; RevisionMask: $00000001; Name: '43430a0'),
    (Chip: $A9A6; RevisionMask: $00000002; Name: '43430'),
    (Chip: $A9A6; RevisionMask: $FFFFFFFC; Name: '43430b0'),
    (Chip: $4345; RevisionMask: $00000200; Name: '43456'),
    (Chip: $4345; RevisionMask: $FFFFFDC0; Name: '43455'),
    (Chip: $A9BE; RevisionMask: $00000040; Name: '43455'),
    (Chip: $4354; RevisionMask: $FFFFFFFF; Name: '4354'),
    (Chip: $4356; RevisionMask: $FFFFFFFF; Name: '4356'),
    (Chip: $4359; RevisionMask: $FFFFFFFF; Name: '4359'),
    (Chip: $AAE7; RevisionMask: $FFFFFFFF; Name: '43752'),
    (Chip: $AAE8; RevisionMask: $FFFFFFFF; Name: '43752'),
    (Chip: $4373; RevisionMask: $FFFFFFFF; Name: '4373'),
    (Chip: $A804; RevisionMask: $FFFFFFFF; Name: '43012'),
    (Chip: $A9AF; RevisionMask: $FFFFFFFF; Name: '43439'));

{ brcmf_fw_alloc_request with the SDIO table: False for an unknown chip.
  Board: nil or the board type. }
function MakeSdioFirmwareNames(Chip, Revision: LongWord; Board: PChar; out Names: TBroadcomFirmwareNames): Boolean;
{ The board type of a root compatible: '/' made '-'. }
procedure MakeBoardType(Compatible: PChar; Buffer: PChar; Capacity: Integer);
{ brcmf_fw_nvram_strip into Output (at least Length + 64 bytes); the
  bytes written, token included (0: no entries). MacAddress: nil, or
  the platform's address (macaddr= replaced). }
function StripNvram(Data: PByte; Length: LongWord; MacAddress: PByte; Output: PByte; Capacity: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

procedure Append(Buffer: PChar; Capacity: Integer; Text: PChar);
var
  Index: Integer;
begin
  Index := 0;
  while (Index < Capacity - 1) and (Buffer[Index] <> #0) do
    Inc(Index);
  while (Index < Capacity - 1) and (Text^ <> #0) do
  begin
    Buffer[Index] := Text^;
    Inc(Index);
    Inc(Text);
  end;
  Buffer[Index] := #0;
end;

procedure MakeName(Buffer: PChar; const Base: array of Char; Board, Extension: PChar);
begin
  Buffer[0] := #0;
  Append(Buffer, FirmwareNameCapacity, @Base[0]);
  if Board <> nil then
  begin
    Append(Buffer, FirmwareNameCapacity, '.');
    Append(Buffer, FirmwareNameCapacity, Board);
  end;
  Append(Buffer, FirmwareNameCapacity, Extension);
end;

function MakeSdioFirmwareNames(Chip, Revision: LongWord; Board: PChar; out Names: TBroadcomFirmwareNames): Boolean;
var
  Index: Integer;
begin
  ZeroMemory(@Names, SizeOf(Names));
  Result := False;
  if Revision >= 32 then
    Exit;
  for Index := 0 to SdioFirmwareMappingCount - 1 do
    if (SdioFirmwareMappings[Index].Chip = Chip) and
      ((SdioFirmwareMappings[Index].RevisionMask and (LongWord(1) shl Revision)) <> 0) then
    begin
      Append(@Names.Base[0], FirmwareNameCapacity, 'brcm/brcmfmac');
      Append(@Names.Base[0], FirmwareNameCapacity, SdioFirmwareMappings[Index].Name);
      Append(@Names.Base[0], FirmwareNameCapacity, '-sdio');
      if (Board <> nil) and (Board^ <> #0) then
      begin
        MakeName(@Names.BoardCode[0], Names.Base, Board, '.bin');
        MakeName(@Names.BoardNvram[0], Names.Base, Board, '.txt');
        MakeName(@Names.BoardClm[0], Names.Base, Board, '.clm_blob');
      end;
      MakeName(@Names.Code[0], Names.Base, nil, '.bin');
      MakeName(@Names.Nvram[0], Names.Base, nil, '.txt');
      MakeName(@Names.Clm[0], Names.Base, nil, '.clm_blob');
      Exit(True);
    end;
end;

procedure MakeBoardType(Compatible: PChar; Buffer: PChar; Capacity: Integer);
var
  Index: Integer;
begin
  Index := 0;
  while (Compatible <> nil) and (Compatible[Index] <> #0) and (Index < Capacity - 1) do
  begin
    if Compatible[Index] = '/' then
      Buffer[Index] := '-'
    else
      Buffer[Index] := Compatible[Index];
    Inc(Index);
  end;
  Buffer[Index] := #0;
end;

type
  TNvramState = (StateIdle, StateKey, StateValue, StateComment, StateEnd);

function IsNvramCharacter(C: Char): Boolean;
begin
  Result := (C <> '#') and (C >= #$20) and (C < #$7F);
end;

function IsWhitespace(C: Char): Boolean;
begin
  Result := (C = ' ') or (C = #13) or (C = #10) or (C = #9);
end;

function StartsWith(Data: PByte; Length, Position: LongWord; Text: PChar): Boolean;
begin
  while Text^ <> #0 do
  begin
    if (Position >= Length) or (Char(Data[Position]) <> Text^) then
      Exit(False);
    Inc(Position);
    Inc(Text);
  end;
  Result := True;
end;

function StripNvram(Data: PByte; Length: LongWord; MacAddress: PByte; Output: PByte; Capacity: LongWord): LongWord;
const
  HexDigits: PChar = '0123456789abcdef';
  DefaultBoardRevision: PChar = 'boardrev=0xff';
var
  State: TNvramState;
  Position, Entry, Used, Count, Padded, Token, Index: LongWord;
  BoardRevisionFound, StripMac: Boolean;
  C: Char;
  Text: PChar;
begin
  Result := 0;
  State := StateIdle;
  Position := 0;
  Entry := 0;
  Used := 0;
  BoardRevisionFound := False;
  StripMac := MacAddress <> nil;
  if Length > MaximumNvramBytes then
    Length := MaximumNvramBytes;
  while Position < Length do
  begin
    C := Char(Data[Position]);
    case State of
      StateIdle:
        begin
          if C = #10 then
            State := StateComment
          else if IsWhitespace(C) or (C = #0) then
            Inc(Position)
          else if C = '#' then
            State := StateComment
          else if IsNvramCharacter(C) then
          begin
            Entry := Position;
            State := StateKey;
          end
          else
            Inc(Position);
        end;
      StateKey:
        begin
          if C = '=' then
          begin
            if StartsWith(Data, Length, Entry, 'RAW1') then
              State := StateComment
            else
              State := StateValue;
            if StartsWith(Data, Length, Entry, 'boardrev') then
              BoardRevisionFound := True;
            if StripMac and StartsWith(Data, Length, Entry, 'macaddr') then
              State := StateComment;
            Inc(Position);
          end
          else if not IsNvramCharacter(C) or (C = ' ') then
            State := StateComment
          else
            Inc(Position);
        end;
      StateValue:
        begin
          if not IsNvramCharacter(C) then
          begin
            Count := Position - Entry;
            if Used + Count + 1 >= MaximumNvramBytes then
              Break;
            if Used + Count + 1 > Capacity then
              Exit(0);
            MoveMemory(@Output[Used], @Data[Entry], Count);
            Inc(Used, Count);
            Output[Used] := 0;
            Inc(Used);
            State := StateIdle;
          end
          else
            Inc(Position);
        end;
      StateComment:
        begin
          { To the end of the line (or of a NUL-ended text). }
          while (Position < Length) and (Data[Position] <> 10) and (Data[Position] <> 0) do
            Inc(Position);
          if (Position < Length) and (Data[Position] = 0) then
          begin
            { strchr found the NUL first: brcmf_nvram_handle_comment
              steps past it. }
          end;
          Inc(Position);
          State := StateIdle;
        end;
    end;
  end;
  if Used = 0 then
    Exit(0);
  if Used + 13 + 1 + 25 + 8 > Capacity then
    Exit(0);
  if not BoardRevisionFound then
  begin
    Text := DefaultBoardRevision;
    while Text^ <> #0 do
    begin
      Output[Used] := Byte(Text^);
      Inc(Used);
      Inc(Text);
    end;
    Output[Used] := 0;
    Inc(Used);
  end;
  if StripMac then
  begin
    Text := 'macaddr=';
    while Text^ <> #0 do
    begin
      Output[Used] := Byte(Text^);
      Inc(Used);
      Inc(Text);
    end;
    for Index := 0 to 5 do
    begin
      Output[Used] := Byte(HexDigits[MacAddress[Index] shr 4]);
      Output[Used + 1] := Byte(HexDigits[MacAddress[Index] and $F]);
      Inc(Used, 2);
      if Index < 5 then
      begin
        Output[Used] := Byte(':');
        Inc(Used);
      end;
    end;
    Output[Used] := 0;
    Inc(Used);
  end;
  Padded := (Used + 1 + 3) and not LongWord(3);
  while Used < Padded do
  begin
    Output[Used] := 0;
    Inc(Used);
  end;
  Token := Padded div 4;
  Token := ((not Token) shl 16) or (Token and $0000FFFF);
  Output[Padded] := Token and $FF;
  Output[Padded + 1] := (Token shr 8) and $FF;
  Output[Padded + 2] := (Token shr 16) and $FF;
  Output[Padded + 3] := Token shr 24;
  Result := Padded + 4;
end;

end.
