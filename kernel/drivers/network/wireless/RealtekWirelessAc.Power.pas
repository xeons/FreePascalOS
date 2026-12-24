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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  Powering the RTL8821C's MAC on and off as rtw88's mac.c does:

    - rtw_mac_pre_system_cfg: RSV_CTRL cleared, USB suspend off for PCIe,
      the PAPE/LNAON pins to WL/BT, the RFE 4/5 pins on, BB and RF held
      in reset;
    - rtw_mac_power_switch: the RPWM toggle when the firmware is still
      there (MCUFW_CTRL 0xC078), REG_CR 0xEA meaning off, then the power
      sequence (card_enable_flow_8821c: carddis_to_cardemu,
      cardemu_to_act; card_disable_flow_8821c: act_to_cardemu,
      cardemu_to_carddis) parsed as rtw_pwr_seq_parser does (the PCI
      interface mask, the cut mask 1 << (cut + 1), byte writes, polls of
      50 us up to 20000 times with a BIT_PFM_WOWL toggle and a second
      try on PCIe, delays);
    - rtw_mac_power_on: when the chip was on already, off and on again;
      then rtw_mac_init_system_cfg (the platform reset and DDMA on, the
      functions, CR_EXT, boot from flash off).
}
unit RealtekWirelessAc.Power;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

type
  TPowerSequenceStep = record
    Offset: Word;
    CutMask, InterfaceMask, Base, Command, Mask, Value: Byte;
  end;

function PowerOnMac(Device: PAcDevice): Boolean;
procedure PowerOffMac(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers;

{$i RealtekWirelessAc.Sequences8821c.inc}

const
  { The results of rtw_mac_power_switch. }
  SwitchDone = 0;
  SwitchAlready = 1;
  SwitchFailed = 2;

procedure PreSystemConfiguration(Device: PAcDevice);
begin
  Write8(Device, RegRsvCtrl, 0);
  Set32(Device, RegHciOptCtrl, BitUsbSusDis);
  Write32(Device, RegPadCtrl1, Read32(Device, RegPadCtrl1) or BitPapeWlbtSel or BitLnaonWlbtSel);
  Write32(Device, RegLedCfg, Read32(Device, RegLedCfg) and not (BitPapeSelEn or BitLnaonSelEn));
  Write32(Device, RegGpioMuxcfg, Read32(Device, RegGpioMuxcfg) or BitWlrfe45En);
  Write8(Device, RegSysFuncEn, Read8(Device, RegSysFuncEn) and not (BitFenBbRstb or BitFenBbGlbRst));
  Write8(Device, RegRfCtrl, Read8(Device, RegRfCtrl) and not (BitRfSdmRstb or BitRfRstb or BitRfEn));
  Write32(Device, RegWlrf1, Read32(Device, RegWlrf1) and not BitWlrf1BbrfEn);
end;

{ do_pwr_poll_cmd: 50 us apart, RTW_PWR_POLLING_CNT times. }
function PollPowerCommand(Device: PAcDevice; Offset: Word; Mask, Target: Byte): Boolean;
var
  Attempt: Integer;
begin
  Target := Target and Mask;
  for Attempt := 0 to RtwPwrPollingCnt do
  begin
    if (Read8(Device, Offset) and Mask) = Target then
      Exit(True);
    WaitMicroseconds(50);
  end;
  Result := (Read8(Device, Offset) and Mask) = Target;
end;

function PowerPolling(Device: PAcDevice; const Step: TPowerSequenceStep): Boolean;
var
  Value: Byte;
begin
  if PollPowerCommand(Device, Step.Offset, Step.Mask, Step.Value) then
    Exit(True);
  { PCIe: toggle BIT_PFM_WOWL and try again. }
  Value := Read8(Device, RegSysPwCtrl);
  Write8(Device, RegSysPwCtrl, Value or BitPfmWowl);
  Write8(Device, RegSysPwCtrl, Value and not BitPfmWowl);
  Result := PollPowerCommand(Device, Step.Offset, Step.Mask, Step.Value);
  if not Result then
    SayValue(Device, 'power sequence: poll failed (offset, mask, value)',
      (LongWord(Step.Offset) shl 16) or (LongWord(Step.Mask) shl 8) or Step.Value);
end;

function RunSequence(Device: PAcDevice; const Steps: array of TPowerSequenceStep): Boolean;
var
  Index: Integer;
  CutMask: Byte;
  Value: Byte;
begin
  CutMask := Byte(1 shl (Device^.CutVersion + 1));
  for Index := 0 to High(Steps) do
  begin
    if Steps[Index].Command = RtwPwrCmdEnd then
      Break;
    if ((Steps[Index].InterfaceMask and RtwPwrIntfPciMsk) = 0) or ((Steps[Index].CutMask and CutMask) = 0) then
      Continue;
    case Steps[Index].Command of
      RtwPwrCmdWrite:
        begin
          Value := Read8(Device, Steps[Index].Offset);
          Value := (Value and not Steps[Index].Mask) or (Steps[Index].Value and Steps[Index].Mask);
          Write8(Device, Steps[Index].Offset, Value);
        end;
      RtwPwrCmdPolling:
        if not PowerPolling(Device, Steps[Index]) then
          Exit(False);
      RtwPwrCmdDelay:
        if Steps[Index].Value = RtwPwrDelayUs then
          WaitMicroseconds(Steps[Index].Offset)
        else
          WaitMicroseconds(LongWord(Steps[Index].Offset) * 1000);
      RtwPwrCmdRead: ;
    else
      Exit(False);
    end;
  end;
  Result := True;
end;

function PowerSwitch(Device: PAcDevice; PowerOn: Boolean): Integer;
var
  Rpwm: Byte;
  CurrentlyOn, Done: Boolean;
begin
  Rpwm := Read8(Device, PcieRpwmAddress);
  if Read16(Device, RegMcufwCtrl) = $C078 then
  begin
    Rpwm := (Rpwm xor BitRpwmToggle) and BitRpwmToggle;
    Write8(Device, PcieRpwmAddress, Rpwm);
  end;
  CurrentlyOn := Read8(Device, RegCr) <> $EA;
  if PowerOn = CurrentlyOn then
    Exit(SwitchAlready);
  if not PowerOn then
    Device^.PoweredOn := False;
  if PowerOn then
    Done := RunSequence(Device, CardDisabledToEmulation) and RunSequence(Device, CardEmulationToActive)
  else
    Done := RunSequence(Device, CardActiveToEmulation) and RunSequence(Device, CardEmulationToDisabled);
  if not Done then
    Exit(SwitchFailed);
  if PowerOn then
    Device^.PoweredOn := True;
  Result := SwitchDone;
end;

procedure InitSystemConfiguration(Device: PAcDevice);
var
  Value: LongWord;
begin
  Write32(Device, RegCpuDmemCon, Read32(Device, RegCpuDmemCon) or BitWlPlatformRst or BitDdmaEn);
  Set8(Device, RegSysFuncEn + 1, ChipSystemFunctionEnable);
  Write8(Device, RegCrExt + 3, (Read8(Device, RegCrExt + 3) and $F0) or $0C);
  Value := Read32(Device, RegMcufwCtrl);
  if (Value and BitBootFspiEn) <> 0 then
  begin
    Write32(Device, RegMcufwCtrl, Value and not BitBootFspiEn);
    Write32(Device, RegGpioMuxcfg, Read32(Device, RegGpioMuxcfg) and not BitFspiEn);
  end;
end;

function PowerOnMac(Device: PAcDevice): Boolean;
var
  Status: Integer;
begin
  PreSystemConfiguration(Device);
  Status := PowerSwitch(Device, True);
  if Status = SwitchAlready then
  begin
    PowerSwitch(Device, False);
    PreSystemConfiguration(Device);
    Status := PowerSwitch(Device, True);
  end;
  if Status <> SwitchDone then
  begin
    SayLine(Device, 'mac power on failed');
    Exit(False);
  end;
  InitSystemConfiguration(Device);
  Result := True;
end;

procedure PowerOffMac(Device: PAcDevice);
begin
  PowerSwitch(Device, False);
end;

end.
