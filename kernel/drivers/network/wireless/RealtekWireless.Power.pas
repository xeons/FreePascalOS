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
  Powering a Realtek 802.11ax chip on and off and reading its efuse:
  rtw8852b_pwr_on_func and rtw8852b_pwr_off_func (the switching
  regulators, the power state machine, the crystal's serial interface,
  isolation, the DMAC and CMAC functions), the power sequence tables of
  the RTL8852A and RTL8852C (rtw89_mac_pwr_seq), the efuse dump
  (rtw89_dump_physical_efuse_map_ddv) and its logical map's MAC address
  and RFE type, and whether the chip boots its firmware securely
  (rtw89_efuse_read_fw_secure_ax).
}
unit RealtekWireless.Power;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device;

{ The chip's power-on (rtw89_mac_power_switch with on); False with a
  log line when a step timed out. }
function PowerOnChip(Device: PRealtekDevice): Boolean;
procedure PowerOffChip(Device: PRealtekDevice);
procedure ReadEfuse(Device: PRealtekDevice);
{ rtw89_mac_write_xtal_si_ax. }
function WriteXtal(Device: PRealtekDevice; Offset, Value, Mask: Byte): Boolean;

implementation

uses
  Memory.KernelHeap,
  Kernel.Scheduler,
  RealtekWireless.Registers,
  RealtekWireless.Models,
  RealtekWireless.EfuseData,
  Debug.Output;

type
  { rtw89_pwr_cfg: a step of a power sequence (PCIe steps only). }
  TPowerStep = record
    Address: Word;
    CvMask: Byte;
    Command: Byte;
    Mask: Byte;
    Value: Byte;
  end;

const
  PowerWrite = 0;
  PowerPoll = 1;
  PowerDelay = 2;
  PowerEnd = 3;

  { rtw8852a_pwron and rtw8852a_pwroff (rtw8852a.c). }
  Rtl8852aPowerOn: array[0..21] of TPowerStep = (
    (Address: $00C6; CvMask: $02; Command: 0; Mask: $40; Value: $40),
    (Address: $0005; CvMask: $FF; Command: 0; Mask: $18; Value: $00),
    (Address: $0005; CvMask: $FF; Command: 0; Mask: $80; Value: $00),
    (Address: $0005; CvMask: $FF; Command: 0; Mask: $04; Value: $00),
    (Address: $0006; CvMask: $FF; Command: 1; Mask: $02; Value: $02),
    (Address: $0006; CvMask: $FF; Command: 0; Mask: $01; Value: $01),
    (Address: $0005; CvMask: $FF; Command: 0; Mask: $01; Value: $01),
    (Address: $0005; CvMask: $FF; Command: 1; Mask: $01; Value: $00),
    (Address: $0088; CvMask: $FF; Command: 0; Mask: $01; Value: $01),
    (Address: $0088; CvMask: $FF; Command: 0; Mask: $01; Value: $00),
    (Address: $0088; CvMask: $FF; Command: 0; Mask: $01; Value: $01),
    (Address: $0088; CvMask: $FF; Command: 0; Mask: $01; Value: $00),
    (Address: $0088; CvMask: $FF; Command: 0; Mask: $01; Value: $01),
    (Address: $0083; CvMask: $FF; Command: 0; Mask: $40; Value: $00),
    (Address: $0080; CvMask: $FF; Command: 0; Mask: $20; Value: $20),
    (Address: $0024; CvMask: $FF; Command: 0; Mask: $1F; Value: $00),
    (Address: $02A0; CvMask: $FF; Command: 0; Mask: $02; Value: $02),
    (Address: $02A2; CvMask: $FF; Command: 0; Mask: $E0; Value: $00),
    (Address: $0071; CvMask: $FF; Command: 0; Mask: $10; Value: $00),
    (Address: $0010; CvMask: $01; Command: 0; Mask: $04; Value: $04),
    (Address: $02A0; CvMask: $01; Command: 0; Mask: $C0; Value: $00),
    (Address: $FFFF; CvMask: $FF; Command: 3; Mask: $00; Value: $00));
  Rtl8852aPowerOff: array[0..10] of TPowerStep = (
    (Address: $02F0; CvMask: $FF; Command: 0; Mask: $FF; Value: $00),
    (Address: $02F1; CvMask: $FF; Command: 0; Mask: $FF; Value: $00),
    (Address: $0006; CvMask: $FF; Command: 0; Mask: $01; Value: $01),
    (Address: $0002; CvMask: $FF; Command: 0; Mask: $03; Value: $00),
    (Address: $0082; CvMask: $FF; Command: 0; Mask: $03; Value: $00),
    (Address: $0005; CvMask: $FF; Command: 0; Mask: $02; Value: $02),
    (Address: $0005; CvMask: $FF; Command: 1; Mask: $02; Value: $00),
    (Address: $0091; CvMask: $FF; Command: 0; Mask: $01; Value: $00),
    (Address: $0092; CvMask: $FF; Command: 0; Mask: $10; Value: $10),
    (Address: $0005; CvMask: $FF; Command: 0; Mask: $04; Value: $04),
    (Address: $FFFF; CvMask: $FF; Command: 3; Mask: $00; Value: $00));


{ rtw89_mac_sub_pwr_seq for PCIe: writes under a mask, polls (2 s),
  delays; steps for other chip versions skipped. }
function RunPowerSequence(Device: PRealtekDevice; const Steps: array of TPowerStep): Boolean;
var
  Index, Waited: Integer;
  ChipVersionMask: Byte;
begin
  Result := False;
  { Not named CvMask: inside "with Steps[Index]" that is the step's. }
  ChipVersionMask := Byte(1 shl Device^.Cv);
  for Index := 0 to High(Steps) do
    with Steps[Index] do
    begin
      if Command = PowerEnd then
        Break;
      if (ChipVersionMask and Steps[Index].CvMask) = 0 then
        Continue;
      case Command of
        PowerWrite:
          Write8(Device, Address, (Read8(Device, Address) and not Mask) or (Value and Mask));
        PowerPoll:
          begin
            Waited := 0;
            while ((Read8(Device, Address) xor Value) and Mask) <> 0 do
            begin
              if Waited >= 2000 then
              begin
                Say(Device, 'power sequence: register 0x');
                DebugWriteHex(Address, 4);
                DebugWrite(' did not become 0x');
                DebugWriteHex(Value, 2);
                DebugWrite(' under 0x');
                DebugWriteHex(Mask, 2);
                SayEnd;
                Exit;
              end;
              SleepMilliseconds(1);
              Inc(Waited);
            end;
          end;
        PowerDelay:
          if Value = 0 then
            WaitMicroseconds(Address)
          else
            SleepMilliseconds(Address);
      end;
    end;
  Result := True;
end;

{ rtw89_mac_write_xtal_si_ax: a write through the crystal's serial
  interface. }
function WriteXtal(Device: PRealtekDevice; Offset, Value, Mask: Byte): Boolean;
begin
  Write32(Device, RegWlanXtalSiCtrl, LongWord(Offset) or (LongWord(Value) shl 8) or (LongWord(Mask) shl 16) or
    (LongWord(XtalSiNormalWrite) shl 24) or BitWlXtalSiCmdPoll);
  Result := PollClear32(Device, RegWlanXtalSiCtrl, BitWlXtalSiCmdPoll, 50);
  if not Result then
  begin
    Say(Device, 'the crystal''s serial interface did not answer, offset 0x');
    DebugWriteHex(Offset, 2);
    SayEnd;
  end;
end;

{ --- Power ------------------------------------------------------------------- }

{ rtw8852b_pwr_on_func. }
function PowerOn8852b(Device: PRealtekDevice): Boolean;
begin
  Result := False;
  if Device^.RfeType = 5 then
    Write16(Device, RegSpsAnaOnCtrl2, Rtl8852bRfe05SpsAna);
  Clear32(Device, RegSysPwCtrl, BitAfsmWlsusEn or BitAfsmPcieSusEn);
  Set32(Device, RegSysPwCtrl, BitDisWlbtPdnsusenSopc);
  Set32(Device, RegWllpsCtrl, BitDisWlbtLpsenLopc);
  Clear32(Device, RegSysPwCtrl, BitApdmHpdn);
  Clear32(Device, RegSysPwCtrl, BitApfmSwlps);
  if not PollSet32(Device, RegSysPwCtrl, BitRdySyspwr, 20) then
    Exit;
  Set32(Device, RegAfeLdoCtrl, BitAonOffPcEn);
  if not PollSet32(Device, RegAfeLdoCtrl, BitAonOffPcEn, 20) then
    Exit;
  { rtw8852b_pwr_sps_dig_off. }
  if Device^.RfeType = 5 then
  begin
    WriteMask32(Device, RegSpsDigOffCtrl0, BitC1L1Mask, 1);
    WriteMask32(Device, RegSpsDigOffCtrl0, BitC2L1Mask, 1);
    WriteMask32(Device, RegSpsDigOffCtrl0, BitC3L1Mask, 2);
    WriteMask32(Device, RegSpsDigOffCtrl0, BitR1L1Mask, 1);
  end
  else
  begin
    WriteMask32(Device, RegSpsDigOffCtrl0, BitC1L1Mask, 1);
    WriteMask32(Device, RegSpsDigOffCtrl0, BitC3L1Mask, 3);
  end;
  Set32(Device, RegSysPwCtrl, BitEnWlon);
  Set32(Device, RegSysPwCtrl, BitApfnOnmac);
  if not PollClear32(Device, RegSysPwCtrl, BitApfnOnmac, 20) then
    Exit;
  Set8(Device, RegPlatformEnable, BitPlatformEn);
  Clear8(Device, RegPlatformEnable, BitPlatformEn);
  Set8(Device, RegPlatformEnable, BitPlatformEn);
  Clear8(Device, RegPlatformEnable, BitPlatformEn);
  Set8(Device, RegPlatformEnable, BitPlatformEn);
  Clear32(Device, RegSysSdioCtrl, BitPcieCalibEnV1);
  Set32(Device, RegSysAdiePadPwrCtrl, BitSymPadpdnWlPta1p3);
  if not WriteXtal(Device, XtalSiAnaparWl, XtalSiGndShdnWl, XtalSiGndShdnWl) then
    Exit;
  Set32(Device, RegSysAdiePadPwrCtrl, BitSymPadpdnWlRfc1p3);
  if not WriteXtal(Device, XtalSiAnaparWl, XtalSiShdnWl, XtalSiShdnWl) or
    not WriteXtal(Device, XtalSiAnaparWl, XtalSiOffWei, XtalSiOffWei) or
    not WriteXtal(Device, XtalSiAnaparWl, XtalSiOffEi, XtalSiOffEi) or
    not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiRfc2rf) or
    not WriteXtal(Device, XtalSiAnaparWl, XtalSiPonWei, XtalSiPonWei) or
    not WriteXtal(Device, XtalSiAnaparWl, XtalSiPonEi, XtalSiPonEi) or
    not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiSram2rfc) or
    not WriteXtal(Device, XtalSiSramCtrl, 0, XtalSiSramDis) or
    not WriteXtal(Device, XtalSiXtalXmd2, 0, XtalSiLdoLps) or
    not WriteXtal(Device, XtalSiXtalXmd4, 0, XtalSiLpsCap) then
    Exit;
  Set32(Device, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  Set32(Device, RegSysIsoCtrl, BitIsoEb2core);
  Clear32(Device, RegSysIsoCtrl, BitPwcEv2efB15);
  SleepMilliseconds(1);
  Clear32(Device, RegSysIsoCtrl, BitPwcEv2efB14);
  Clear32(Device, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  { Not before the efuse is read (no power calibration known): the
    defaults of the regulator, as rtw89 for an unread or uncalibrated
    efuse. }
  if Device^.EfuseValid then
  begin
    WriteMask32(Device, RegSpsDigOnCtrl0, BitVolL1Mask, $9);
    WriteMask32(Device, RegSpsDigOnCtrl0, BitVrefpfmLMask, $A);
    if Device^.Cv = ChipVersionCbv then
    begin
      Set32(Device, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
      WriteMask16(Device, RegHciLdoCtrl, BitRAxVadjMask, $A);
      Clear32(Device, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
    end;
  end;
  Set32(Device, RegDmacFuncEn, DmacFunctions);
  Set32(Device, RegCmacFuncEn, CmacFunctions);
  WriteMask32(Device, RegEecsEeskFuncSel, BitPinmuxEeskFuncSelMask, PinmuxEeskFuncSelBtLog);
  Result := True;
end;

{ rtw8852b_pwr_off_func (PCIe). }
procedure PowerOff8852b(Device: PRealtekDevice);

const
  XtalSiWlRfcS0 = $80;
  XtalSiRf00 = $1;
  XtalSiWlRfcS1 = $81;
  XtalSiRf10 = $1;
  RegWlrfCtrl = $2F0;
  BitAfcAfedig = $20000;
  RegSysFuncEn = $2;
  BitFenBbResets = $2 or $1;
  BitApfmOffmac = $200;
  SwLpsOption = $1A0B2;
  RegSysSwrCtrl1 = $10;
  BitSymCtrlSpsPwmfreq = $400;
  BitRegZcdcHMask = $60000;
begin
  Device^.PoweredOn := False;
  if Device^.RfeType = 5 then
    Write16(Device, RegSpsAnaOnCtrl2, Rtl8852bRfe05SpsAna);
  if not WriteXtal(Device, XtalSiAnaparWl, XtalSiRfc2rf, XtalSiRfc2rf) or
    not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiOffEi) or
    not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiOffWei) or
    not WriteXtal(Device, XtalSiWlRfcS0, 0, XtalSiRf00) or
    not WriteXtal(Device, XtalSiWlRfcS1, 0, XtalSiRf10) or
    not WriteXtal(Device, XtalSiAnaparWl, XtalSiSram2rfc, XtalSiSram2rfc) or
    not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiPonEi) or
    not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiPonWei) then
    Exit;
  Set32(Device, RegSysPwCtrl, BitEnWlon);
  Clear32(Device, RegWlrfCtrl, BitAfcAfedig);
  Clear8(Device, RegSysFuncEn, BitFenBbResets);
  Clear32(Device, RegSysAdiePadPwrCtrl, BitSymPadpdnWlRfc1p3);
  if not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiShdnWl) then
    Exit;
  Clear32(Device, RegSysAdiePadPwrCtrl, BitSymPadpdnWlPta1p3);
  if not WriteXtal(Device, XtalSiAnaparWl, 0, XtalSiGndShdnWl) then
    Exit;
  Set32(Device, RegSysPwCtrl, BitApfmOffmac);
  if not PollClear32(Device, RegSysPwCtrl, BitApfmOffmac, 20) then
    Exit;
  Write32(Device, RegWllpsCtrl, SwLpsOption);
  Set32(Device, RegSysSwrCtrl1, BitSymCtrlSpsPwmfreq);
  WriteMask32(Device, RegSpsDigOnCtrl0, BitRegZcdcHMask, $3);
  Set32(Device, RegSysPwCtrl, BitApfmSwlps);
end;

{ --- Efuse -------------------------------------------------------------------- }

{ rtw89_dump_physical_efuse_map_ddv. }
function DumpEfuse(Device: PRealtekDevice; Map: PByte; Start, Bytes: Integer): Boolean;
var
  Address, Waited: Integer;
  Control: LongWord;
begin
  Result := False;
  Set8(Device, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  Write16(Device, RegSysIsoCtrl, Read16(Device, RegSysIsoCtrl) or BitPwcEv2efB14);
  SleepMilliseconds(1);
  Write16(Device, RegSysIsoCtrl, Read16(Device, RegSysIsoCtrl) or BitPwcEv2efB15);
  Write16(Device, RegSysIsoCtrl, Read16(Device, RegSysIsoCtrl) and not BitIsoEb2core);
  if (Device^.Model^.Chip = ChipRtl8852b) and (Device^.Cv = ChipVersionCav) then
    Set32(Device, RegEfuseCtrl1V1, BitEfBurst);
  for Address := 0 to Bytes - 1 do
  begin
    Write32(Device, RegEfuseCtrl, (LongWord(Start + Address) shl 16) and BitEfAddrMask);
    Waited := 0;
    repeat
      Control := Read32(Device, RegEfuseCtrl);
      Inc(Waited);
    until ((Control and BitEfRdy) <> 0) or (Waited > 100000);
    if (Control and BitEfRdy) = 0 then
      Exit;
    Map[Address] := Control and $FF;
  end;
  if (Device^.Model^.Chip = ChipRtl8852b) and (Device^.Cv = ChipVersionCav) then
    Clear32(Device, RegEfuseCtrl1V1, BitEfBurst);
  Write16(Device, RegSysIsoCtrl, Read16(Device, RegSysIsoCtrl) or BitIsoEb2core);
  Write16(Device, RegSysIsoCtrl, Read16(Device, RegSysIsoCtrl) and not BitPwcEv2efB15);
  SleepMilliseconds(1);
  Write16(Device, RegSysIsoCtrl, Read16(Device, RegSysIsoCtrl) and not BitPwcEv2efB14);
  Clear8(Device, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  Result := True;
end;

procedure ReadEfuse(Device: PRealtekDevice);
var
  Physical, Logical: PByte;
  Index: Integer;
begin
  Physical := AllocateKernelMemory(Device^.Model^.PhysicalEfuseBytes);
  Logical := AllocateKernelMemory(Device^.Model^.LogicalEfuseBytes);
  if (Physical = nil) or (Logical = nil) then
    Exit;
  if (Read16(Device, RegSysWlEfuseCtrl) and BitAutoloadSus) = 0 then
  begin
    Say(Device, 'the efuse autoload did not finish');
    SayEnd;
  end;
  if DumpEfuse(Device, Physical, 0, Device^.Model^.PhysicalEfuseBytes) and
    DecodeLogicalEfuse(Physical, Device^.Model^.PhysicalEfuseBytes, Device^.Model^.SecureControlEfuseBytes,
    Logical, Device^.Model^.LogicalEfuseBytes) then
  begin
    for Index := 0 to 5 do
      Device^.Address[Index] := Logical[EfuseMacAddressOffset + Index];
    Device^.RfeType := Logical[EfuseRfeTypeOffset];
    Device^.EfuseValid := True;
    if Device^.Model^.Chip = ChipRtl8852b then
      ParseEfuse8852b(Logical, Device^.Efuse);
    Say(Device, 'efuse: MAC address ');
    for Index := 0 to 5 do
    begin
      if Index > 0 then
        DebugWrite(':');
      DebugWriteHex(Device^.Address[Index], 2);
    end;
    DebugWrite(', RFE type ');
    DebugWriteDecimal(Device^.RfeType);
    SayEnd;
  end
  else
  begin
    Say(Device, 'the efuse could not be read');
    SayEnd;
  end;
  { rtw89_read_phycap: the calibration bytes at physical 0x580. }
  if Device^.EfuseValid and (Device^.Model^.Chip = ChipRtl8852b) and
    DumpEfuse(Device, Physical, PhycapAddress, PhycapBytes) then
  begin
    ParsePhycap8852b(Physical, Device^.Efuse);
    Say(Device, 'efuse: thermal ');
    DebugWriteHex(Device^.Efuse.Thermal[0], 2);
    DebugWrite('/');
    DebugWriteHex(Device^.Efuse.Thermal[1], 2);
    DebugWrite(', RX gain offsets ');
    if Device^.Efuse.OffsetValid then
      DebugWrite('programmed')
    else
      DebugWrite('none');
    DebugWrite(', power calibration ');
    if Device^.Efuse.PowerCalibrated then
      DebugWrite('done')
    else
      DebugWrite('not done');
    DebugWrite(', thermal trim ');
    if Device^.Efuse.ThermalTrimValid then
      DebugWrite('yes')
    else
      DebugWrite('no');
    SayEnd;
  end;
  FreeKernelMemory(Physical);
  FreeKernelMemory(Logical);
end;

{ rtw89_efuse_read_fw_secure_ax: the external PN and customer bytes at
  0x5EC say whether the chip only runs signed firmware. }
procedure ReadSecureBoot(Device: PRealtekDevice);
var
  Bytes: array[0..1] of Byte;
begin
  if not DumpEfuse(Device, @Bytes[0], EfuseExternalPnAddress, 2) then
    Exit;
  Device^.SecureBoot := not ((Bytes[0] = $FF) and (Bytes[1] = $FF));
  Say(Device, 'efuse 0x5EC: ');
  DebugWriteHex(Bytes[0], 2);
  DebugWrite(' ');
  DebugWriteHex(Bytes[1], 2);
  if Device^.SecureBoot then
    DebugWrite(' - this chip boots signed firmware only (MSS); the key choice is not translated, the download may be refused')
  else
    DebugWrite(' - no secure boot');
  SayEnd;
end;

function PowerOnChip(Device: PRealtekDevice): Boolean;
begin
  { rtw89_mac_reset_pwr_state_ax: a MAC left on (by the firmware or a
    previous driver) is switched off first, as rtw89_mac_pwr_on retries. }
  if ReadMask32(Device, RegIcPwrState, BitWlmacPwrSteMask) = MacAxMacOn then
  begin
    SayLine(Device, 'the MAC was left powered on; powering it off first');
    PowerOffChip(Device);
  end;
  case Device^.Model^.Chip of
    ChipRtl8852a: Result := RunPowerSequence(Device, Rtl8852aPowerOn);
    ChipRtl8852b: Result := PowerOn8852b(Device);
  else
    Result := False;
  end;
  if not Result then
    Exit;
  Device^.PoweredOn := True;
  ReadSecureBoot(Device);
end;

procedure PowerOffChip(Device: PRealtekDevice);
begin
  case Device^.Model^.Chip of
    ChipRtl8852a: RunPowerSequence(Device, Rtl8852aPowerOff);
    ChipRtl8852b: PowerOff8852b(Device);
  end;
  Device^.PoweredOn := False;
  Device^.FirmwareReady := False;
end;

end.
