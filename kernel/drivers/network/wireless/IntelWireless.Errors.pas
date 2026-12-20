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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  When the firmware fails (a software error or NMI interrupt, a command
  never answered): its error event tables, read from the device's SRAM
  at the addresses the alive notification gave (fw/dump.c's
  iwl_fwrt_dump_lmac_error_log and _umac_error_log), written to the boot
  log, one named field a line, between clear markers - what to send back
  from a real machine. Also the secure-boot status and program counters
  when the firmware never came alive.
}
unit IntelWireless.Errors;

{$mode objfpc}
{$pointermath on}

interface

uses
  IntelWireless.Transport;

procedure DumpFirmwareError(Transport: PIntelTransport; LmacTable, UmacTable: LongWord);
{ iwl_fw_lookup_assert_desc (fw/img.c): the name iwlwifi prints for an
  error_id, the CPU bits (0xF0000000) aside; ADVANCED_SYSASSERT for any
  it does not list. }
function FirmwareAssertName(ErrorId: LongWord): PChar;
procedure DumpBootFailure(Transport: PIntelTransport);

implementation

uses
  IntelWireless.Registers,
  Debug.Output;

const
  LmacNames: array[0..37] of PChar = ('valid', 'error_id', 'trm_hw_status0', 'trm_hw_status1', 'blink2',
    'ilink1', 'ilink2', 'data1', 'data2', 'data3', 'bcon_time', 'tsf_low', 'tsf_hi', 'gp1', 'gp2', 'fw_rev_type',
    'major', 'minor', 'hw_ver', 'brd_ver', 'log_pc', 'frame_ptr', 'stack_ptr', 'hcmd', 'isr0', 'isr1', 'isr2',
    'isr3', 'isr4', 'last_cmd_id', 'wait_event', 'l2p_control', 'l2p_duration', 'l2p_mhvalid', 'l2p_addr_match',
    'lmpm_pmg_sel', 'u_timestamp', 'flow_handler');
  UmacNames: array[0..14] of PChar = ('valid', 'error_id', 'blink1', 'blink2', 'ilink1', 'ilink2', 'data1',
    'data2', 'data3', 'umac_major', 'umac_minor', 'frame_pointer', 'stack_pointer', 'cmd_header', 'nic_isr_pref');

type
  TAssertName = record
    Number: LongWord;
    Name: PChar;
  end;

const
  AssertNames: array[0..20] of TAssertName = ((Number: $34; Name: 'NMI_INTERRUPT_WDG'), (Number: $35; Name:
    'SYSASSERT'), (Number: $37; Name: 'UCODE_VERSION_MISMATCH'), (Number: $38; Name: 'BAD_COMMAND'), (Number: $39;
    Name: 'BAD_COMMAND'), (Number: $3C; Name: 'NMI_INTERRUPT_DATA_ACTION_PT'), (Number: $3D; Name: 'FATAL_ERROR'),
    (Number: $46; Name: 'NMI_TRM_HW_ERR'), (Number: $4C; Name: 'NMI_INTERRUPT_TRM'), (Number: $54; Name:
    'NMI_INTERRUPT_BREAK_POINT'), (Number: $5C; Name: 'NMI_INTERRUPT_WDG_RXF_FULL'), (Number: $64; Name:
    'NMI_INTERRUPT_WDG_NO_RBD_RXF_FULL'), (Number: $66; Name: 'NMI_INTERRUPT_HOST'), (Number: $70; Name:
    'NMI_INTERRUPT_LMAC_FATAL'), (Number: $71; Name: 'NMI_INTERRUPT_UMAC_FATAL'), (Number: $73; Name:
    'NMI_INTERRUPT_OTHER_LMAC_FATAL'), (Number: $7C; Name: 'NMI_INTERRUPT_ACTION_PT'), (Number: $84; Name:
    'NMI_INTERRUPT_UNKNOWN'), (Number: $86; Name: 'NMI_INTERRUPT_INST_ACTION_PT'), (Number: $88; Name:
    'NMI_INTERRUPT_PREG'), (Number: $0010070D; Name: 'PNVM_MISSING'));

function FirmwareAssertName(ErrorId: LongWord): PChar;
var
  Index: Integer;
begin
  for Index := 0 to High(AssertNames) do
    if AssertNames[Index].Number = (ErrorId and $0FFFFFFF) then
      Exit(AssertNames[Index].Name);
  Result := 'ADVANCED_SYSASSERT';
end;

procedure Line(Name: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWrite('  ');
  DebugWrite(Name);
  DebugWrite(' = 0x');
  DebugWriteHex(Value, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure Title(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure DumpTable(Transport: PIntelTransport; Address: LongWord; const Names: array of PChar);
var
  Words: array[0..39] of LongWord;
  Index: Integer;
begin
  if (Address = 0) or not ReadDeviceMemory(Transport, Address, @Words[0], Length(Names)) then
  begin
    Title('  (the table could not be read)');
    Exit;
  end;
  for Index := 0 to High(Names) do
    Line(Names[Index], Words[Index]);
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWrite('  (error_id is ');
  DebugWrite(FirmwareAssertName(Words[1]));
  DebugWriteLine(' in iwlwifi''s names)');
  DebugEndMessage;
end;

procedure DumpFirmwareError(Transport: PIntelTransport; LmacTable, UmacTable: LongWord);
begin
  Title('---- firmware error dump: send these lines back ----');
  Line('csr_hw_rev', ReadRegister(Transport, CsrHardwareRevision));
  Line('csr_hw_rf_id', ReadRegister(Transport, CsrHardwareRfId));
  Line('csr_gp_cntrl', ReadRegister(Transport, CsrGeneralControl));
  Line('csr_int', ReadRegister(Transport, CsrInterrupt));
  Line('lmac_table', LmacTable);
  Title('LMAC error table:');
  DumpTable(Transport, LmacTable, LmacNames);
  Line('umac_table', UmacTable);
  Title('UMAC error table:');
  DumpTable(Transport, UmacTable, UmacNames);
  Line('umac_pc', ReadPrph(Transport, PrphUmacCurrentPc + UmacPrphOffset));
  Line('lmac1_pc', ReadPrph(Transport, PrphLmac1CurrentPc + UmacPrphOffset));
  Title('---- end of the firmware error dump ----');
end;

procedure DumpBootFailure(Transport: PIntelTransport);
begin
  Title('---- the firmware did not come alive: send these lines back ----');
  Line('csr_hw_rev', ReadRegister(Transport, CsrHardwareRevision));
  Line('csr_hw_rf_id', ReadRegister(Transport, CsrHardwareRfId));
  Line('csr_gp_cntrl', ReadRegister(Transport, CsrGeneralControl));
  Line('csr_int', ReadRegister(Transport, CsrInterrupt));
  Line('csr_hw_if_config', ReadRegister(Transport, CsrHardwareInterfaceConfig));
  Line('msix_hw_causes', ReadRegister(Transport, MsixHardwareCauses));
  Line('msix_fh_causes', ReadRegister(Transport, MsixFhCauses));
  Line('csr_ltr_long_val', ReadRegister(Transport, CsrLtrLongValueAd));
  Line('csr_ltr_last_msg', ReadRegister(Transport, CsrLtrLastMessage));
  Line('csr_iml_resp', ReadRegister(Transport, CsrImlResponse));
  Line('ureg_chick', ReadPrph(Transport, PrphUmacChicken + UmacPrphOffset));
  { What the driver saw: the ALIVE cause (the RFH set up) and the
    restocks, the IML spin, the receive ring's indexes. }
  Line('alive_interrupt_seen', Ord(Transport^.AliveInterruptSeen));
  Line('restocks', Transport^.RestockCount);
  Line('iml_loaded_seen', Ord(Transport^.ImlLoaded));
  Line('rx_free_write_index', Transport^.WriteIndex);
  Line('rx_read_index', Transport^.ReadIndex);
  if Transport^.Status.Address <> nil then
    Line('rx_closed_index', PWord(Transport^.Status.Address)^);
  if Transport^.PrphInfo.Address <> nil then
  begin
    Line('prph_info_boot_stage', PLongWord(Transport^.PrphInfo.Address)^);
    Line('prph_info_ipc_status', PLongWord(Transport^.PrphInfo.Address + 4)^);
  end;
  Line('secure_boot_cpu1', ReadPrph(Transport, PrphSecureBootCpu1Status + UmacPrphOffset));
  Line('secure_boot_cpu2', ReadPrph(Transport, PrphSecureBootCpu2Status + UmacPrphOffset));
  Line('sb_modify_cfg', ReadPrph(Transport, PrphSecureBootModifyConfig + UmacPrphOffset));
  Line('lmac1_pd_notification', ReadPrph(Transport, PrphLmac1PowerDownNotification + UmacPrphOffset));
  Line('hpm_secondary_device_state', ReadPrph(Transport, PrphSecondaryDeviceState + UmacPrphOffset));
  Line('umac_pc', ReadPrph(Transport, PrphUmacCurrentPc + UmacPrphOffset));
  Line('lmac1_pc', ReadPrph(Transport, PrphLmac1CurrentPc + UmacPrphOffset));
  Title('---- end ----');
end;

end.
