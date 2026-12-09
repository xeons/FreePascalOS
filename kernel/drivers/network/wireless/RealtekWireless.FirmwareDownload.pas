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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Downloading the firmware to a Realtek 802.11ax chip's WLAN CPU
  (rtw89's fw.c: rtw89_fw_download, __rtw89_fw_download,
  rtw89_fw_download_suit, __rtw89_fw_download_hdr,
  __rtw89_fw_download_main, rtw89_fw_check_rdy): the CPU stopped and
  started in download mode, the header sent as an H2C once the H2C path
  is ready, the sections in pieces of 2020 bytes on the command channel
  once the download path is ready, then the CPU's status polled until
  the firmware says it is up. Five attempts, as rtw89 makes.
}
unit RealtekWireless.FirmwareDownload;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.FirmwareFile;

function DownloadFirmware(Device: PRealtekDevice; const Image: TRealtekImage): Boolean;

implementation

uses
  Memory.KernelHeap,
  Kernel.Scheduler,
  RealtekWireless.Registers,
  RealtekWireless.Descriptors,
  RealtekWireless.Mac,
  RealtekWireless.Pci,
  Debug.Output;

const
  ClassFirmwareDownload = 3;
  FunctionHeaderDownload = 0;
  Attempts = 5;

function SendHeader(Device: PRealtekDevice; const Image: TRealtekImage; Buffer: PByte): Boolean;
var
  Length: Integer;
begin
  Length := DownloadHeader(Image, Buffer + H2cHeaderBytes, CommandSlotBytes - 64);
  if Length = 0 then
    Exit(False);
  FillH2cHeader(Buffer, CategoryMac, ClassFirmwareDownload, FunctionHeaderDownload, Device^.H2cSequence, Length,
    False, False, True);
  Result := SendCommand(Device, Buffer, Length + H2cHeaderBytes, True, 100);
end;

function SendSections(Device: PRealtekDevice; const Image: TRealtekImage): Boolean;
var
  Index: Integer;
  Remaining, Piece: LongWord;
  Source: PByte;
begin
  Result := False;
  for Index := 0 to Image.SectionCount - 1 do
  begin
    if Image.Sections[Index].Ignore then
      Continue;
    Source := Image.Data + Image.Sections[Index].Offset;
    Remaining := Image.Sections[Index].Length;
    while Remaining > 0 do
    begin
      Piece := Remaining;
      if Piece > SectionPartBytes then
        Piece := SectionPartBytes;
      if not SendCommand(Device, Source, Piece, True, 500) then
      begin
        Say(Device, 'firmware download: the command ring stayed full in section ');
        DebugWriteDecimal(Index);
        SayEnd;
        Exit;
      end;
      Inc(Source, Piece);
      Dec(Remaining, Piece);
    end;
  end;
  Result := True;
end;

function TryDownload(Device: PRealtekDevice; const Image: TRealtekImage; Buffer: PByte): Boolean;
var
  Waited: Integer;
  Status: Byte;
begin
  Result := False;
  DisableWlanCpu(Device);
  if not EnableWlanCpuForDownload(Device) then
    Exit;
  if not WaitDownloadPath(Device, True) then
  begin
    SayValue(Device, 'firmware download: the H2C path did not become ready, WCPU_FW_CTRL',
      Read32(Device, RegWcpuFwCtrl));
    Exit;
  end;
  if not SendHeader(Device, Image, Buffer) then
  begin
    SayLine(Device, 'firmware download: the header could not be sent');
    Exit;
  end;
  if not WaitDownloadPath(Device, False) then
  begin
    SayValue(Device, 'firmware download: the header was not taken (no download path), WCPU_FW_CTRL',
      Read32(Device, RegWcpuFwCtrl));
    Exit;
  end;
  Write32(Device, RegHaltH2cCtrl, 0);
  Write32(Device, RegHaltC2hCtrl, 0);
  if not SendSections(Device, Image) then
    Exit;
  if not WaitCommandsTaken(Device, 200) then
    SayLine(Device, 'firmware download: the chip did not take every piece');
  Device^.H2cSequence := 0;
  SleepMilliseconds(5);
  { RTW89_FWDL_CHECK_FREERTOS_DONE: up to 400 ms. }
  Waited := 0;
  repeat
    Status := FirmwareStatus(Device);
    if Status = FirmwareStatusReady then
    begin
      Device^.FirmwareReady := True;
      Exit(True);
    end;
    if Status in [FirmwareStatusChecksumFailed, FirmwareStatusSecurityFailed, FirmwareStatusCvMismatch] then
      Break;
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited > 400;
  DumpDownloadFailure(Device);
end;

function DownloadFirmware(Device: PRealtekDevice; const Image: TRealtekImage): Boolean;
var
  Attempt: Integer;
  Buffer: PByte;
begin
  Result := False;
  Buffer := AllocateKernelMemory(CommandSlotBytes);
  if Buffer = nil then
    Exit;
  Say(Device, 'downloading the firmware: ');
  DebugWriteDecimal(DownloadPieceCount(Image));
  DebugWrite(' pieces of up to 2020 bytes');
  SayEnd;
  for Attempt := 1 to Attempts do
  begin
    if TryDownload(Device, Image, Buffer) then
    begin
      Say(Device, 'firmware running (attempt ');
      DebugWriteDecimal(Attempt);
      DebugWrite(')');
      SayEnd;
      Result := True;
      Break;
    end;
    Say(Device, 'firmware download attempt ');
    DebugWriteDecimal(Attempt);
    DebugWrite(' failed, status ');
    DebugWrite(StatusName(FirmwareStatus(Device)));
    SayEnd;
  end;
  FreeKernelMemory(Buffer);
end;

end.
