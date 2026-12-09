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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The firmware download of the connac2 chips (mt76's mt792x_core.c
  mt792x_load_firmware, mt76_connac_mcu.c mt76_connac2_load_patch,
  mt76_connac2_load_ram, mt76_connac_mcu_send_ram_firmware):

    1. NIC_POWER_CTRL (mt76_connac_mcu_restart), then the MCU's state in
       MT_CONN_ON_MISC should say "powered on";
    2. the ROM patch: the patch semaphore taken (or "already patched"),
       each region announced (PATCH_START_REQ: address, length, the mode
       from its security information) and sent in 4 KiB FW_SCATTER
       chunks on the download ring, PATCH_FINISH_REQ, the semaphore
       released;
    3. the RAM code's regions the same way (TARGET_ADDRESS_LEN_REQ; the
       "not downloaded" ones skipped, the override address kept), then
       FW_START_REQ with the override option;
    4. MT_CONN_ON_MISC must show the N9 ready within 1.5 s.

  Logged step by step, so a log from the hardware shows where it stopped.
}
unit MediatekWireless.Download;

{$mode objfpc}
{$pointermath on}

interface

uses
  MediatekWireless.FirmwareFile,
  MediatekWireless.Device;

{ The ROM patch (steps 1 and 2). }
function DownloadPatch(Device: PMediatekDevice; Data: PByte; Size: LongWord): Boolean;
{ The RAM code (steps 3 and 4). }
function DownloadRam(Device: PMediatekDevice; Data: PByte; Size: LongWord): Boolean;

implementation

uses
  Kernel.Scheduler,
  IntelWireless.Bytes,
  MediatekWireless.Messages,
  Debug.Output;

function Restart(Device: PMediatekDevice): Boolean;
var
  Request: array[0..3] of Byte;
  Status: LongInt;
begin
  Request[0] := 1;
  Request[1] := 0;
  Request[2] := 0;
  Request[3] := 0;
  Result := SendMcu(Device, McuNicPowerControl, @Request[0], 4, False, Status);
end;

function PatchSemaphore(Device: PMediatekDevice; Take: Boolean; out Answer: LongInt): Boolean;
var
  Request: array[0..3] of Byte;
begin
  PutLong(@Request[0], 0, Ord(Take));
  Result := SendMcu(Device, McuPatchSemaphore, @Request[0], 4, True, Answer);
end;

function AnnounceRegion(Device: PMediatekDevice; const Region: TMediatekRegion): Boolean;
var
  Request: array[0..11] of Byte;
  Status: LongInt;
begin
  PutLong(@Request[0], 0, Region.Address);
  PutLong(@Request[0], 4, Region.Length);
  PutLong(@Request[0], 8, Region.Mode);
  Result := SendMcu(Device, DownloadStartCommand(Region.Address), @Request[0], 12, True, Status) and (Status = 0);
end;

function SendRegions(Device: PMediatekDevice; Data: PByte; const Firmware: TMediatekFirmware;
  What: PChar): Boolean;
var
  Index: Integer;
  Region: TMediatekRegion;
begin
  Result := False;
  for Index := 0 to Firmware.RegionCount - 1 do
  begin
    Region := Firmware.Regions[Index];
    if Region.Skip then
      Continue;
    if not AnnounceRegion(Device, Region) then
    begin
      SayDevice(Device, What);
      DebugWrite(': the download request for region ');
      DebugWriteDecimal(Index);
      DebugWrite(' (0x');
      DebugWriteHex(Region.Address, 8);
      DebugWrite(', ');
      DebugWriteDecimal(Region.Length);
      DebugWrite(' bytes, mode 0x');
      DebugWriteHex(Region.Mode, 8);
      DebugWrite(') failed');
      SayEnd;
      Exit;
    end;
    if not SendFirmwareData(Device, Data + Region.Offset, Region.Length) then
      Exit;
  end;
  Result := True;
end;

function DownloadPatch(Device: PMediatekDevice; Data: PByte; Size: LongWord): Boolean;
var
  Firmware: TMediatekFirmware;
  Answer, Status: LongInt;
  Request: array[0..3] of Byte;
begin
  Result := False;
  if not ParseMediatekPatch(Data, Size, Firmware) then
  begin
    SayDevice(Device, 'the ROM patch is unusable: ');
    DebugWrite(Firmware.Problem);
    SayEnd;
    Exit;
  end;
  Restart(Device);
  if not PollChip(Device, ConnOnMisc, FirmwareStateMask, FirmwarePoweredOn, 1000) then
  begin
    SayDevice(Device, 'the MCU is not ready for the download (CONN_ON_MISC 0x');
    DebugWriteHex(ReadChip(Device, ConnOnMisc), 8);
    DebugWrite('); trying anyway');
    SayEnd;
  end;
  if not PatchSemaphore(Device, True, Answer) then
    Exit;
  case Answer of
    PatchIsDownloaded:
      begin
        SayDevice(Device, 'the ROM patch is in already');
        SayEnd;
        Exit(True);
      end;
    PatchNotDownloadedSemaphoreSuccess: ;
  else
    SayDevice(Device, 'the patch semaphore was refused (');
    DebugWriteSignedDecimal(Answer);
    DebugWrite(')');
    SayEnd;
    Exit;
  end;
  Result := SendRegions(Device, Data, Firmware, 'ROM patch');
  if Result then
  begin
    FillChar(Request, SizeOf(Request), 0);
    Result := SendMcu(Device, McuPatchFinish, @Request[0], 4, True, Status) and (Status = 0);
    if not Result then
    begin
      SayDevice(Device, 'the patch did not start (PATCH_FINISH_REQ ');
      DebugWriteSignedDecimal(Status);
      DebugWrite(')');
      SayEnd;
    end;
  end;
  if not PatchSemaphore(Device, False, Answer) or (Answer <> PatchReleasedSemaphore) then
  begin
    SayDevice(Device, 'the patch semaphore was not released');
    SayEnd;
    Result := False;
  end;
  if Result then
  begin
    SayDevice(Device, 'ROM patch downloaded: ');
    DebugWriteDecimal(Firmware.RegionCount);
    DebugWrite(' regions, version 0x');
    DebugWriteHex(Firmware.PatchVersion, 8);
    SayEnd;
  end;
end;

function DownloadRam(Device: PMediatekDevice; Data: PByte; Size: LongWord): Boolean;
var
  Firmware: TMediatekFirmware;
  Index: Integer;
  Override, Option: LongWord;
  Request: array[0..7] of Byte;
  Status: LongInt;
begin
  Result := False;
  if not ParseMediatekRam(Data, Size, Firmware) then
  begin
    SayDevice(Device, 'the RAM code is unusable: ');
    DebugWrite(Firmware.Problem);
    SayEnd;
    Exit;
  end;
  if not SendRegions(Device, Data, Firmware, 'RAM code') then
    Exit;
  Override := 0;
  for Index := 0 to Firmware.RegionCount - 1 do
    if Firmware.Regions[Index].Override and not Firmware.Regions[Index].Skip then
      Override := Firmware.Regions[Index].Address;
  Option := 0;
  if Override <> 0 then
    Option := FirmwareStartOverride;
  PutLong(@Request[0], 0, Option);
  PutLong(@Request[0], 4, Override);
  if not SendMcu(Device, McuFirmwareStart, @Request[0], 8, True, Status) then
  begin
    SayDevice(Device, 'FW_START_REQ was not answered');
    SayEnd;
    Exit;
  end;
  if not PollChip(Device, ConnOnMisc, FirmwareN9Ready, FirmwareN9Ready, 1500) then
  begin
    SayDevice(Device, 'the firmware did not come up (CONN_ON_MISC 0x');
    DebugWriteHex(ReadChip(Device, ConnOnMisc), 8);
    DebugWrite(')');
    SayEnd;
    Exit;
  end;
  SayDevice(Device, 'RAM code running: ');
  DebugWrite(@Firmware.Version[0]);
  DebugWrite(', built ');
  DebugWrite(@Firmware.BuildDate[0]);
  SayEnd;
  Result := True;
end;

end.
