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
  Suspend to RAM and Wake-on-WLAN on the MT7921 family (mt7921/pci.c
  mt7921_pci_suspend and _resume; mt7921/main.c mt7921_suspend and
  _resume with mt76_connac_mcu_set_suspend_iter):

    - suspending: the chip woken from runtime power save; with a
      connection and Wake-on-WLAN asked for (mt7921.wowlan=on, magic or
      disconnect) the firmware is left watching it (suspend mode with
      the WoW DTIM, the WoW control: magic packet, disconnection and
      beacon loss), else the connection is ended; then the radio LED
      off, the host interface suspended (HIF_CTRL), deep sleep on, the
      WFDMA stopped, the interrupts off and the chip handed to the
      firmware;
    - resuming: the chip taken back, the WFDMA set up again, the host
      interface resumed, deep sleep as it was, the WoW control stopped
      and the suspend mode left (the connection the firmware kept goes
      on), the country sent again, the radio LED on.

  GTK rekeying, ARP and neighbour offloads and WoW patterns are not
  given to the firmware: a group rekey while asleep is missed (the
  "disconnect" trigger wakes the machine when the access point gives
  up on it).
}
unit MediatekWireless.Suspend;

{$mode objfpc}

interface

uses
  MediatekWireless.Adapter;

{ mt7921.wowlan: the triggers (0: off). }
function WakeOnWirelessTriggers: Byte;
procedure SuspendMediatekAdapter(Context: Pointer);
procedure ResumeMediatekAdapter(Context: Pointer);

implementation

uses
  Kernel.Options,
  Kernel.Mutex,
  IntelWireless.Bytes,
  Wireless.Devices,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.SuspendCommands,
  MediatekWireless.Device,
  MediatekWireless.Station,
  MediatekWireless.Country,
  MediatekWireless.PowerManagement,
  Debug.Output;

const
  RadioLedOn = 2;
  RadioLedOff = 3;

function WakeOnWirelessTriggers: Byte;
var
  Value: array[0..15] of Char;
begin
  Result := 0;
  if not GetKernelOptionValue('mt7921.wowlan', @Value[0], SizeOf(Value)) then
    Exit;
  case Value[0] of
    'm': Result := WakeOnMagicPacket;
    'd': Result := WakeOnDisconnect or WakeOnBeaconLost;
    'o':
      if Value[1] = 'n' then
        Result := WakeOnMagicPacket or WakeOnDisconnect or WakeOnBeaconLost;
  end;
end;

function Send(Adapter: PMediatekAdapter; Command: LongWord; Length: Integer; Wait: Boolean): Boolean;
var
  Status: LongInt;
begin
  Result := SendMcu(@Adapter^.Device, Command, @Adapter^.CommandBuffer[0], Length, Wait, Status) and (Status = 0);
end;

procedure Say(Adapter: PMediatekAdapter; Text: PChar);
begin
  SayDevice(@Adapter^.Device, Text);
  SayEnd;
end;

procedure SuspendMediatekAdapter(Context: Pointer);
var
  Adapter: PMediatekAdapter;
  Triggers: Byte;
begin
  Adapter := PMediatekAdapter(Context);
  if not Adapter^.Running then
    Exit;
  AcquireMutex(WirelessLock);
  WakeMediatekAdapter(Adapter);
  Adapter^.WakeArmed := False;
  Triggers := WakeOnWirelessTriggers;
  if Adapter^.Associated and (Triggers <> 0) then
  begin
    { mt76_connac_mcu_set_suspend_iter(suspend). }
    FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
    Send(Adapter, McuUniCommand(McuUniSuspend), BuildSuspendMode(@Adapter^.CommandBuffer[0], BssIndex, True, 1, True),
      True);
    Adapter^.WakeArmed := Send(Adapter, McuUniCommand(McuUniSuspend), BuildWakeControl(@Adapter^.CommandBuffer[0],
      BssIndex, True, Triggers), True);
    if Adapter^.WakeArmed then
      Say(Adapter, 'Wake-on-WLAN armed for the suspend')
    else
      Say(Adapter, 'the firmware refused Wake-on-WLAN');
  end;
  if not Adapter^.WakeArmed and Adapter^.Associated then
  begin
    if Adapter^.Wireless <> nil then
      WirelessConnectionLost(Adapter^.Wireless);
    MediatekLeave(Adapter);
  end;
  { mt7921_pci_suspend. }
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
  Send(Adapter, McuExtCommand(McuExtRadioOnOff), BuildRadioLed(@Adapter^.CommandBuffer[0], RadioLedOff), False);
  if not Send(Adapter, McuUniCommand(McuUniHifControl), BuildHifSuspend(@Adapter^.CommandBuffer[0], True), True) then
    Say(Adapter, 'the host interface suspend was not answered');
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
  Send(Adapter, McuCeCommand(McuCeChipConfig), BuildDeepSleep(@Adapter^.CommandBuffer[0], True), False);
  Adapter^.Running := False;
  Adapter^.Suspended := True;
  ReleaseMutex(WirelessLock);
  StopDma(@Adapter^.Device);
  if not ReleaseToFirmware(@Adapter^.Device) then
    Say(Adapter, 'firmware own failed before the suspend');
end;

procedure ResumeMediatekAdapter(Context: Pointer);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if not Adapter^.Suspended then
    Exit;
  Adapter^.Suspended := False;
  if not TakeBackFromFirmware(@Adapter^.Device) or not StartDma(@Adapter^.Device) then
  begin
    Say(Adapter, 'the chip did not come back from the suspend; send this log');
    Adapter^.Failed := True;
    if Adapter^.Wireless <> nil then
      WirelessFirmwareFailed(Adapter^.Wireless);
    Exit;
  end;
  AcquireMutex(WirelessLock);
  Adapter^.Running := True;
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
  if not Send(Adapter, McuUniCommand(McuUniHifControl), BuildHifSuspend(@Adapter^.CommandBuffer[0], False), True) then
    Say(Adapter, 'the host interface resume was not answered');
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
  Send(Adapter, McuCeCommand(McuCeChipConfig), BuildDeepSleep(@Adapter^.CommandBuffer[0], Adapter^.PowerSaveAllowed),
    False);
  if Adapter^.WakeArmed then
  begin
    { mt76_connac_mcu_set_suspend_iter(resume). }
    Send(Adapter, McuUniCommand(McuUniSuspend), BuildSuspendMode(@Adapter^.CommandBuffer[0], BssIndex, False, 1,
      True), True);
    Send(Adapter, McuUniCommand(McuUniSuspend), BuildWakeControl(@Adapter^.CommandBuffer[0], BssIndex, False,
      WakeOnWirelessTriggers), True);
    Adapter^.WakeArmed := False;
    Say(Adapter, 'awake again; the connection the firmware kept goes on');
  end;
  ApplyCountry(Adapter, True);
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
  Send(Adapter, McuExtCommand(McuExtRadioOnOff), BuildRadioLed(@Adapter^.CommandBuffer[0], RadioLedOn), False);
  ReleaseMutex(WirelessLock);
end;

end.
