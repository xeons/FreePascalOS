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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The firmware files as ath10k_core_probe_fw fetches them, from the
  chip's directory (hw_params.fw.dir): firmware-6.bin down to
  firmware-2.bin, the first that parses (ath10k_core_fetch_firmware_files);
  then the board data (ath10k_core_fetch_board_file): board-2.bin's entry
  for the board name with the SMBIOS variant, without it, and (the same
  for PCI) without the chip id; else board-pci-<bus id>.bin or board.bin
  whole (board API 1). The bring-up thread waits for each request.
}
unit AtherosWireless.FirmwareFetch;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

{ 0, or a negated error (the firmware is in Device^.Firmware). }
function FetchFirmwareFiles(Device: PAtherosDevice): Integer;
{ ath10k_core_check_smbios: the board variant from SMBIOS type 0xF8. }
procedure CheckSmbiosVariant(Device: PAtherosDevice);
{ The board data in Device^.Board, BoardLength, BoardApi. }
function FetchBoardFile(Device: PAtherosDevice): Integer;

implementation

uses
  Kernel.Events,
  Kernel.Threads,
  Io.Pci,
  Io.Firmware,
  Firmware.ReportTables,
  Abi.SystemCalls,
  Debug.Output,
  AtherosWireless.FirmwareFile;

const
  ErrorNotFound = -2;
  ErrorNoData = -61;
  NameBytes = 96;

type
  TFetch = record
    Done: TEvent;
    Data: PByte;
    Size: QWord;
    Index: LongInt;
  end;
  PFetch = ^TFetch;
  TNames = array[0..MaximumFirmwareNames - 1, 0..NameBytes - 1] of Char;

procedure Delivered(Context: Pointer; Data: PByte; Size: QWord; NameIndex: LongInt);
var
  Fetch: PFetch;
begin
  Fetch := PFetch(Context);
  Fetch^.Data := Data;
  Fetch^.Size := Size;
  Fetch^.Index := NameIndex;
  SignalEvent(Fetch^.Done);
end;

procedure Append(Name: PChar; var Position: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Position < NameBytes - 1) do
  begin
    Name[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Name[Position] := #0;
end;

procedure AppendHex(Name: PChar; var Position: Integer; Value: LongWord; Digits: Integer);
const
  HexDigits: PChar = '0123456789abcdef';
var
  Index: Integer;
begin
  for Index := Digits - 1 downto 0 do
    if Position < NameBytes - 1 then
    begin
      Name[Position] := HexDigits[(Value shr (Index * 4)) and $F];
      Inc(Position);
    end;
  Name[Position] := #0;
end;

{ The chip's directory, a slash, then File. }
procedure FileName(Device: PAtherosDevice; Name: PChar; FileText: PChar);
var
  Position: Integer;
begin
  Position := 0;
  Name[0] := #0;
  Append(Name, Position, Device^.Chip^.Directory);
  Append(Name, Position, '/');
  Append(Name, Position, FileText);
end;

{ The first of Names[First..Count - 1] there is: 0, and its index. }
const
  StopPollMilliseconds = 100;

function Fetch(Device: PAtherosDevice; var Names: TNames; First, Count: Integer; Flags: LongWord;
  out Data: PByte; out Size: QWord; out Index: Integer): Integer;
var
  Pointers: array[0..MaximumFirmwareNames - 1] of PChar;
  Request: TFetch;
  Position: Integer;
begin
  for Position := First to Count - 1 do
    Pointers[Position - First] := @Names[Position][0];
  InitializeEvent(Request.Done, EventKindNotification, False);
  Request.Data := nil;
  Request.Size := 0;
  Request.Index := -1;
  RequestDeviceFirmware(Device^.Node, @Pointers[0], Count - First, Flags, @Delivered, @Request);
  { A driver's stop while the request is held (no system volume yet)
    withdraws it; one being answered is waited for. }
  while WaitForEventWithOptions(Request.Done, StopPollMilliseconds, False) <> WaitSignaled do
    if Device^.Stopping and (WithdrawFirmwareRequests(@Request) > 0) then
      Exit(ErrorNotFound);
  Data := Request.Data;
  Size := Request.Size;
  Index := -1;
  if (Data = nil) or (Request.Index < 0) then
    Exit(ErrorNotFound);
  Index := First + Request.Index;
  Result := 0;
end;

function FetchFirmwareFiles(Device: PAtherosDevice): Integer;
var
  Names: TNames;
  Api, Count, First, Index: Integer;
  Short: array[0..15] of Char;
  Data: PByte;
  Size: QWord;
begin
  Count := 0;
  for Api := FirmwareApiNewest downto FirmwareApiOldest do
  begin
    AtherosFirmwareName(Api, @Short[0]);
    FileName(Device, @Names[Count][0], @Short[0]);
    Inc(Count);
  end;
  First := 0;
  while First < Count do
  begin
    Result := Fetch(Device, Names, First, Count, 0, Data, Size, Index);
    if Result <> 0 then
      Break;
    if ParseAtherosFirmware(Data, LongWord(Size), Device^.Firmware) = FirmwareOk then
    begin
      Device^.FirmwareData := Data;
      Device^.FirmwareSize := Size;
      Device^.FirmwareApi := FirmwareApiNewest - Index;
      Exit(0);
    end;
    SayDevice(Device, 'could not use ');
    DebugWrite(@Names[Index][0]);
    DebugWrite(', trying older api');
    SayEnd;
    ReleaseFirmware(Data);
    First := Index + 1;
  end;
  SayDevice(Device, 'could not fetch firmware files from ');
  DebugWrite(Device^.Chip^.Directory);
  DebugWrite(' (make wifi-firmware, then make system-disk)');
  SayEnd;
  Result := ErrorNotFound;
end;

procedure CheckSmbiosVariant(Device: PAtherosDevice);
var
  Header: TAbiSmbiosTables;
  Table: PByte;
begin
  Device^.Identity.Variant[0] := #0;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit;
  if not FindAtherosBoardVariant(Table, Header.TableLength, @Device^.Identity.Variant[0],
    SizeOf(Device^.Identity.Variant)) then
    Device^.Identity.Variant[0] := #0;
end;

function FetchBoardFile(Device: PAtherosDevice): Integer;
var
  Names: TNames;
  Data, Board: PByte;
  Size: QWord;
  Index, Position: Integer;
  BoardLength: LongWord;
  Candidates: array[0..1, 0..BoardNameCapacity - 1] of Char;
  Candidate: Integer;
begin
  Device^.Identity.Vendor := Device^.Pci^.VendorId;
  Device^.Identity.Device := Device^.Pci^.DeviceId;
  Device^.Identity.SubsystemVendor := PciRead16(Device^.Pci, $2C);
  Device^.Identity.SubsystemDevice := PciRead16(Device^.Pci, $2E);
  { Board API 2. }
  FileName(Device, @Names[0][0], 'board-2.bin');
  if Fetch(Device, Names, 0, 1, FirmwareOptional, Data, Size, Index) = 0 then
  begin
    BuildAtherosBoardName(Device^.Identity, True, @Candidates[0][0], BoardNameCapacity);
    BuildAtherosBoardName(Device^.Identity, False, @Candidates[1][0], BoardNameCapacity);
    for Candidate := 0 to 1 do
      if FindAtherosBoardData(Data, LongWord(Size), @Candidates[Candidate][0], Board, BoardLength) = FirmwareOk then
      begin
        Device^.BoardFile := Data;
        Device^.BoardFileSize := Size;
        Device^.Board := Board;
        Device^.BoardLength := BoardLength;
        Device^.BoardApi := 2;
        SayDevice(Device, 'board data for ');
        DebugWrite(@Candidates[Candidate][0]);
        SayEnd;
        Exit(0);
      end;
    SayDevice(Device, 'failed to fetch board data for ');
    DebugWrite(@Candidates[0][0]);
    DebugWrite(' from board-2.bin');
    SayEnd;
    ReleaseFirmware(Data);
  end;
  { Board API 1: board-pci-<dev_name>.bin, then board.bin. }
  Position := 0;
  Names[0][0] := #0;
  Append(@Names[0][0], Position, 'board-pci-0000:');
  AppendHex(@Names[0][0], Position, Device^.Pci^.Bus, 2);
  Append(@Names[0][0], Position, ':');
  AppendHex(@Names[0][0], Position, Device^.Pci^.Device, 2);
  Append(@Names[0][0], Position, '.');
  AppendHex(@Names[0][0], Position, Device^.Pci^.FunctionNumber, 1);
  Append(@Names[0][0], Position, '.bin');
  Move(Names[0], Names[2], NameBytes);
  FileName(Device, @Names[0][0], @Names[2][0]);
  FileName(Device, @Names[1][0], 'board.bin');
  if Fetch(Device, Names, 0, 2, FirmwareOptional, Data, Size, Index) <> 0 then
  begin
    SayDevice(Device, 'failed to fetch board-2.bin or board.bin from ');
    DebugWrite(Device^.Chip^.Directory);
    SayEnd;
    Exit(ErrorNoData);
  end;
  Device^.BoardFile := Data;
  Device^.BoardFileSize := Size;
  Device^.Board := Data;
  Device^.BoardLength := LongWord(Size);
  Device^.BoardApi := 1;
  Result := 0;
end;

end.
