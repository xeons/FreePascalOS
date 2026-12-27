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
  Bringing an MT7921/MT7922 up once its firmware files are loaded, as
  mt7921's init work and start do (mt7921/init.c __mt7921_init_hardware,
  mt7921_mac_init; mt7921/mcu.c mt7921_run_firmware; mt7921/main.c
  __mt7921_start, mt7921_add_interface):

    - the firmware's normal mode (MT_SWDEF_MODE), driver own, L0s off;
    - the ROM patch and the RAM code (MediatekWireless.Download), up to
      three tries with a WFDMA/WFSYS reset between them;
    - NIC capabilities (MAC address, streams, bands, 6 GHz), the firmware
      log off (or on with mt7921.fwlog=1), EFUSE_BUFFER_MODE;
    - the MAC: maximum receive lengths, the WTBL entries' counters
      cleared, the bands' TMAC/RMAC/MIB/DMA/RCPI settings, the RTS
      threshold - without hardware de-aggregation and receive header
      translation (mt76 turns both on; the 802.11 layer takes 802.11
      frames and does A-MSDUs itself);
    - the CLC tables from the RAM code (MediatekWireless.Country);
    - MAC_INIT_CTRL, the country (CLC, channel domain, rate power
      limits: the world until another is known), SET_RX_PATH on channel
      1, the radio LED;
    - the station interface (DEV_INFO_UPDATE, the BSS's basic record),
      deep sleep ("KeepFullPwr", off with mt7921.powersave=off) and the
      receive filter (SET_RX_FILTER with MT7921_FILTER_ENABLE:
      mt7921_configure_filter once the interface is up).
}
unit MediatekWireless.BringUp;

{$mode objfpc}
{$pointermath on}

interface

uses
  MediatekWireless.Adapter;

{ Runs the bring-up; False with the reason logged. Stops early (True)
  at the stage mt7921.stage names. }
function BringUpAdapter(Adapter: PMediatekAdapter): Boolean;
{ MAC_INIT_CTRL (the radio on or off for the 802.11 layer). }
function SetMacEnabled(Adapter: PMediatekAdapter; Enabled: Boolean): Boolean;

implementation

uses
  Kernel.Scheduler,
  IntelWireless.Bytes,
  Wireless.Definitions,
  Wireless.Adapters,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.Device,
  MediatekWireless.Download,
  MediatekWireless.Country,
  Debug.Output;

const
  MdpDcr0 = $820CD000;
  MdpDcr1 = $820CD004;
  MdpDeaggregation = $8000;
  MdpReceiveHeaderTranslation = $80000;
  WtblUpdate = $820D4230;
  WtblUpdateBusy = $80000000;
  WtblUpdateClearAdmCount = $1000;
  RadioLedEnable = 1;
  RadioLedOn = 2;

function TmacBase(Band: Integer): LongWord;
begin
  if Band <> 0 then
    Result := $820F4000
  else
    Result := $820E4000;
end;

function RmacBase(Band: Integer): LongWord;
begin
  if Band <> 0 then
    Result := $820F5000
  else
    Result := $820E5000;
end;

function MibBase(Band: Integer): LongWord;
begin
  if Band <> 0 then
    Result := $820FD000
  else
    Result := $820ED000;
end;

function DmaBase(Band: Integer): LongWord;
begin
  if Band <> 0 then
    Result := $820F7000
  else
    Result := $820E7000;
end;

function WtblOffBase(Band: Integer): LongWord;
begin
  if Band <> 0 then
    Result := $820F9000
  else
    Result := $820E9000;
end;

procedure ModifyChip(Device: PMediatekDevice; Address, Mask, Value: LongWord);
begin
  WriteChip(Device, Address, (ReadChip(Device, Address) and not Mask) or (Value and Mask));
end;

{ mt7921_mac_wtbl_update. }
function UpdateWtbl(Device: PMediatekDevice; Index: Integer; Mask: LongWord): Boolean;
begin
  ModifyChip(Device, WtblUpdate, $3FF or Mask, LongWord(Index and $3FF) or Mask);
  Result := PollChip(Device, WtblUpdate, WtblUpdateBusy, 0, 5);
end;

{ mt792x_mac_init_band. }
procedure InitializeBand(Device: PMediatekDevice; Band: Integer);
begin
  ModifyChip(Device, TmacBase(Band) + $0F4, $3F, $3F);
  SetChipBits(Device, TmacBase(Band) + $0F4, $40000 or $20000);
  SetChipBits(Device, RmacBase(Band) + $3C4, $40000000);
  SetChipBits(Device, RmacBase(Band) + $380, $40000000);
  SetChipBits(Device, MibBase(Band) + $004, $100);
  SetChipBits(Device, MibBase(Band) + $004, $200);
  ModifyChip(Device, DmaBase(Band), $FFF8, LongWord(1536) shl 3);
  ClearChipBits(Device, DmaBase(Band), $800000);
  ModifyChip(Device, WtblOffBase(Band) + $008, $C0000000 or $03000000, $03000000);
end;

function Send(Adapter: PMediatekAdapter; Command: LongWord; Length: Integer; Wait: Boolean): Boolean;
var
  Status: LongInt;
begin
  Result := SendMcu(@Adapter^.Device, Command, @Adapter^.CommandBuffer[0], Length, Wait, Status) and (Status = 0);
end;

procedure Clear(Adapter: PMediatekAdapter);
begin
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
end;

function InitializeMac(Adapter: PMediatekAdapter): Boolean;
var
  Device: PMediatekDevice;
  Index: Integer;
begin
  Device := @Adapter^.Device;
  ModifyChip(Device, MdpDcr1, $FFF8, LongWord(1536) shl 3);
  ClearChipBits(Device, MdpDcr0, MdpDeaggregation or MdpReceiveHeaderTranslation);
  for Index := 0 to WtblSize - 1 do
    UpdateWtbl(Device, Index, WtblUpdateClearAdmCount);
  InitializeBand(Device, 0);
  InitializeBand(Device, 1);
  Clear(Adapter);
  Result := Send(Adapter, McuExtCommand($3E), BuildRtsThreshold(@Adapter^.CommandBuffer[0], $92B, 0), True);
end;

function SetMacEnabled(Adapter: PMediatekAdapter; Enabled: Boolean): Boolean;
begin
  Clear(Adapter);
  Result := Send(Adapter, McuExtCommand($46), BuildMacEnable(@Adapter^.CommandBuffer[0], 0, Enabled), True);
end;

function ReadCapabilities(Adapter: PMediatekAdapter): Boolean;
var
  Answer: array[0..1023] of Byte;
  AnswerLength: Integer;
  Status: LongInt;
begin
  Result := SendMcuCommand(@Adapter^.Device, McuCeCommand(McuCeGetNicCapability), nil, 0, True, Status,
    @Answer[0], SizeOf(Answer), AnswerLength) and ParseNicCapabilities(@Answer[0], AnswerLength, Adapter^.Nic);
  if not Result then
  begin
    SayDevice(@Adapter^.Device, 'the NIC capabilities were not read');
    SayEnd;
    Exit;
  end;
  if Adapter^.Nic.HasAddress then
    Move(Adapter^.Nic.Address[0], Adapter^.Address[0], 6);
  SayDevice(@Adapter^.Device, 'MAC address ');
  DebugWriteHex(Adapter^.Address[0], 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Address[1], 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Address[2], 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Address[3], 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Address[4], 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Address[5], 2);
  DebugWrite(', ');
  DebugWriteDecimal(Adapter^.Nic.Streams);
  DebugWrite(' streams, bands');
  if Adapter^.Nic.Has2Ghz then
    DebugWrite(' 2.4');
  if Adapter^.Nic.Has5Ghz then
    DebugWrite(' 5');
  if Adapter^.Nic.Has6Ghz then
    DebugWrite(' 6');
  DebugWrite(' GHz');
  if Adapter^.Nic.HasHe then
    DebugWrite(', HE');
  SayEnd;
end;

function AddInterface(Adapter: PMediatekAdapter): Boolean;
var
  Bss: TBssParameters;
begin
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniDeviceInfo), BuildDeviceInfo(@Adapter^.CommandBuffer[0], OwnMacIndex, 0,
    Adapter^.Address, True), True);
  if not Result then
    Exit;
  FillChar(Bss, SizeOf(Bss), 0);
  Bss.BssIndex := BssIndex;
  Bss.OwnMacIndex := OwnMacIndex;
  Bss.Active := True;
  Bss.ConnectionType := ConnectionInfraStation;
  Bss.ConnectionState := 1;
  Bss.BroadcastWlanIndex := BssWlanIndex;
  Bss.StationWlanIndex := BssWlanIndex;
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssBasic(@Adapter^.CommandBuffer[0], Bss, False), True);
  UpdateWtbl(@Adapter^.Device, BssWlanIndex, WtblUpdateClearAdmCount);
end;

function Start(Adapter: PMediatekAdapter): Boolean;
var
  Channel: TMediatekChannel;
begin
  Result := False;
  if not SetMacEnabled(Adapter, True) then
  begin
    SayDevice(@Adapter^.Device, 'MAC_INIT_CTRL failed');
    SayEnd;
    Exit;
  end;
  { The country in force (the world at first): CLC, the channel domain,
    the rate power limits. }
  ApplyCountry(Adapter, True);
  Channel := MediatekChannelOf(2412, 20, 0);
  Clear(Adapter);
  if not Send(Adapter, McuExtCommand($4E), BuildChannelInfo(@Adapter^.CommandBuffer[0], Channel, Adapter^.AntennaMask,
    SwitchNormal, False), True) then
  begin
    SayDevice(@Adapter^.Device, 'SET_RX_PATH failed');
    SayEnd;
    Exit;
  end;
  Clear(Adapter);
  Send(Adapter, McuExtCommand(McuExtRadioOnOff), BuildRadioLed(@Adapter^.CommandBuffer[0], RadioLedEnable), False);
  Clear(Adapter);
  Send(Adapter, McuExtCommand(McuExtRadioOnOff), BuildRadioLed(@Adapter^.CommandBuffer[0], RadioLedOn), False);
  if not AddInterface(Adapter) then
  begin
    SayDevice(@Adapter^.Device, 'the station interface was not added (DEV_INFO/BSS_INFO)');
    SayEnd;
    Exit;
  end;
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeChipConfig), BuildDeepSleep(@Adapter^.CommandBuffer[0], Adapter^.PowerSaveAllowed),
    False);
  { The interface is up: mac80211's ieee80211_configure_filter (from
    the netdev's set_rx_mode) calls mt7921_configure_filter, which sends
    SET_RX_FILTER in filter mode (1) with MT7921_FILTER_ENABLE and none
    of FIF_FCSFAIL, FIF_CONTROL, FIF_OTHER_BSS (a station interface asks
    for none), not waiting for the answer. Linux sends the same again
    on multicast list changes; the flags are the same every time. }
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeSetRxFilter), BuildRxFilter(@Adapter^.CommandBuffer[0], RxFilterEnable, 0, 0), False);
  Result := True;
end;

function LoadFirmware(Adapter: PMediatekAdapter): Boolean;
var
  Device: PMediatekDevice;
  Attempt: Integer;
begin
  Device := @Adapter^.Device;
  Result := False;
  for Attempt := 1 to 3 do
  begin
    if Attempt > 1 then
    begin
      SayDevice(Device, 'resetting the WFDMA and WFSYS for another try');
      SayEnd;
      if not ResetDma(Device) then
        Continue;
    end;
    WriteChip(Device, SoftwareDefinedMode, 0);
    if not DriverOwn(Device) then
    begin
      SayDevice(Device, 'driver own timed out (TOP_LPCR_HOST_BAND0)');
      SayEnd;
      Continue;
    end;
    SetChipBits(Device, PcieMacPowerManagement, PcieMacL0sDisable);
    if not DownloadPatch(Device, Adapter^.PatchData, Adapter^.PatchSize) then
    begin
      ReportEventRings(Device, 'the ROM patch failed');
      Continue;
    end;
    ReportEventRings(Device, 'after the ROM patch');
    if Adapter^.Stage <= StagePatch then
      Exit(True);
    if not DownloadRam(Device, Adapter^.RamData, Adapter^.RamSize) then
    begin
      ReportEventRings(Device, 'the RAM code failed');
      Continue;
    end;
    ReportEventRings(Device, 'after the RAM code');
    Exit(True);
  end;
end;

function BringUpAdapter(Adapter: PMediatekAdapter): Boolean;
begin
  Result := LoadFirmware(Adapter);
  if not Result then
  begin
    SayDevice(@Adapter^.Device, 'the firmware could not be started; send this log');
    SayEnd;
    Exit;
  end;
  if Adapter^.Stage <= StageRam then
  begin
    SayDevice(@Adapter^.Device, 'stopped after this stage (mt7921.stage)');
    SayEnd;
    Exit;
  end;
  Result := ReadCapabilities(Adapter);
  if not Result then
    Exit;
  FillAdapterCapabilities(Adapter);
  LoadClcTables(Adapter);
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeFirmwareLog), BuildFirmwareLog(@Adapter^.CommandBuffer[0],
    Ord(Adapter^.FirmwareLog)), False);
  Clear(Adapter);
  Result := Send(Adapter, McuExtCommand(McuExtEfuseBufferMode), BuildEfuseBufferMode(@Adapter^.CommandBuffer[0]), True);
  if not Result then
  begin
    SayDevice(@Adapter^.Device, 'EFUSE_BUFFER_MODE failed');
    SayEnd;
    Exit;
  end;
  Result := InitializeMac(Adapter) and Start(Adapter);
  if Result then
  begin
    Adapter^.Running := True;
    ReportEventRings(@Adapter^.Device, 'at bring-up''s end');
    SayDevice(@Adapter^.Device, 'ready: ');
    DebugWrite(Adapter^.Name);
    DebugWrite(', firmware ');
    DebugWrite(@Adapter^.FirmwareVersion[0]);
    SayEnd;
  end;
end;

end.
