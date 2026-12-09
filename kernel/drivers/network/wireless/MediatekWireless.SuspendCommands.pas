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
  The MT7921 family's suspend commands (mt76_connac_mcu.c
  mt76_connac_mcu_set_suspend_mode, _set_wow_ctrl, _set_hif_suspend):
  UNI_SUSPEND_MODE_SETTING, the Wake-on-WLAN control with its GPIO
  parameters (the firmware's own pin), and the host interface's suspend
  (HIF_CTRL basic, PCIe).

  Pure: the host test checks them against mt76's layouts.
}
unit MediatekWireless.SuspendCommands;

{$mode objfpc}
{$pointermath on}

interface

const
  { UNI_WOW_DETECT_TYPE_*. }
  WakeOnMagicPacket = $01;
  WakeOnDisconnect = $04;
  WakeOnGtkRekeyFailure = $08;
  WakeOnBeaconLost = $10;
  { PM_WOWLAN_REQ_START / _STOP. }
  WakeControlStart = 1;
  WakeControlStop = 2;

  SuspendModeBytes = 4 + 12;
  WakeControlBytes = 4 + 12 + 16;
  HifSuspendBytes = 4 + 12;

{ UNI_SUSPEND_MODE_SETTING (enable, mdtim, wow_suspend). }
function BuildSuspendMode(Buffer: PByte; BssIndex: Byte; Enable: Boolean; DtimMultiple: Byte;
  WakeOnWirelessSuspend: Boolean): Integer;
{ UNI_SUSPEND_WOW_CTRL and UNI_SUSPEND_WOW_GPIO_PARAM, waking the PCIe
  host interface. }
function BuildWakeControl(Buffer: PByte; BssIndex: Byte; Start: Boolean; Triggers: Byte): Integer;
{ HIF_CTRL's basic record for PCIe. }
function BuildHifSuspend(Buffer: PByte; Suspend: Boolean): Integer;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

const
  UniSuspendModeSetting = 0;
  UniSuspendWakeControl = 1;
  UniSuspendWakeGpio = 2;
  HifPcie = 2;

function BuildSuspendMode(Buffer: PByte; BssIndex: Byte; Enable: Boolean; DtimMultiple: Byte;
  WakeOnWirelessSuspend: Boolean): Integer;
begin
  FillChar(Buffer^, SuspendModeBytes, 0);
  Buffer[0] := BssIndex;
  PutWord(Buffer, 4, UniSuspendModeSetting);
  PutWord(Buffer, 6, 12);
  Buffer[8] := Ord(Enable);
  Buffer[9] := DtimMultiple;
  Buffer[10] := Ord(WakeOnWirelessSuspend);
  Result := SuspendModeBytes;
end;

function BuildWakeControl(Buffer: PByte; BssIndex: Byte; Start: Boolean; Triggers: Byte): Integer;
begin
  FillChar(Buffer^, WakeControlBytes, 0);
  Buffer[0] := BssIndex;
  PutWord(Buffer, 4, UniSuspendWakeControl);
  PutWord(Buffer, 6, 12);
  if Start then
    Buffer[8] := WakeControlStart
  else
    Buffer[8] := WakeControlStop;
  Buffer[9] := Triggers;
  Buffer[10] := HifPcie;
  PutWord(Buffer, 16, UniSuspendWakeGpio);
  PutWord(Buffer, 18, 16);
  { gpio_pin 0xff: the firmware's choice. }
  Buffer[20] := $FF;
  Result := WakeControlBytes;
end;

function BuildHifSuspend(Buffer: PByte; Suspend: Boolean): Integer;
begin
  FillChar(Buffer^, HifSuspendBytes, 0);
  Buffer[0] := HifPcie;
  PutWord(Buffer, 4, 0);
  PutWord(Buffer, 6, 12);
  Buffer[8] := Ord(Suspend);
  Result := HifSuspendBytes;
end;

end.
