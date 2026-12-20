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
  The AX210 family's boot without the hardware: the context info and the
  PRPH scratch the driver builds (IntelWireless.ContextInfo) checked
  field by field against iwlwifi's C layout (WirelessTest.IntelLayouts.inc,
  from pcie/iwl-context-info-v2.h), the firmware's LMAC, UMAC and paging
  chunks placed as iwl_pcie_init_fw_sec places them (with linux-firmware's
  ty-a0-gf-a0-89 when it is there), the ALIVE notification decoded at
  alive.h's offsets, and the boot's register values (the LTR iwlwifi
  writes, the RFH write index, UREG_CHICK).
}
unit WirelessTest.IntelBoot;

{$mode objfpc}{$H+}

interface

procedure TestIntelBoot(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  IntelWireless.Registers,
  IntelWireless.FirmwareFile,
  IntelWireless.ContextInfo,
  IntelWireless.Alive;

{$i WirelessTest.IntelLayouts.inc}

function Long(const Bytes: array of Byte; Offset: Integer): LongWord;
begin
  Result := Bytes[Offset] or (LongWord(Bytes[Offset + 1]) shl 8) or (LongWord(Bytes[Offset + 2]) shl 16) or
    (LongWord(Bytes[Offset + 3]) shl 24);
end;

function Quad(const Bytes: array of Byte; Offset: Integer): QWord;
begin
  Result := Long(Bytes, Offset) or (QWord(Long(Bytes, Offset + 4)) shl 32);
end;

function Half(const Bytes: array of Byte; Offset: Integer): Word;
begin
  Result := Bytes[Offset] or (Word(Bytes[Offset + 1]) shl 8);
end;

procedure TestContextInfo;
var
  Context: array[0..ContextInfoBytes - 1] of Byte;
  Addresses: TContextInfoAddresses;
begin
  Check(ContextInfoBytes = IwlSize_iwl_context_info_v2, 'context info: 104 bytes as iwl_context_info_v2');
  FillChar(Context, SizeOf(Context), $EE);
  Addresses.PrphInfo := $0000001234560000;
  Addresses.CompletionIndex := $0000000200001000;
  Addresses.CommandRing := $0000000300002000;
  Addresses.CompletionRing := $0000000400003000;
  Addresses.FreeRing := $0000000500004000;
  Addresses.PrphScratch := $0000000600005000;
  Addresses.CommandRingEntries := 128;
  Addresses.CompletionRingEntries := 512;
  BuildContextInfo(@Context[0], Addresses);
  Check(Quad(Context, IwlAt_iwl_context_info_v2_prph_info_base_addr) = Addresses.PrphInfo,
    'context info: the PRPH info page');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_cr_head_idx_arr_base_addr) = Addresses.CompletionIndex,
    'context info: the completion ring''s index (rb_stts)');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_tr_tail_idx_arr_base_addr) = Addresses.PrphInfo + 2048,
    'context info: the dummy transfer-ring tails at half the PRPH info page');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_cr_tail_idx_arr_base_addr) = Addresses.PrphInfo + 3072,
    'context info: the dummy completion-ring tails at three quarters');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_tr_head_idx_arr_base_addr) = 0, 'context info: no transfer heads');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_mtr_base_addr) = Addresses.CommandRing,
    'context info: the command ring (MTR)');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_mcr_base_addr) = Addresses.CompletionRing,
    'context info: the completion ring (MCR)');
  Check(Half(Context, IwlAt_iwl_context_info_v2_mtr_size) = 4, 'context info: TFD_QUEUE_CB_SIZE(128) = 4');
  Check(Half(Context, IwlAt_iwl_context_info_v2_mcr_size) = 9, 'context info: RX_QUEUE_CB_SIZE(512) = 9');
  Check(Quad(Context, IwlAt_iwl_context_info_v2_prph_scratch_base_addr) = Addresses.PrphScratch,
    'context info: the PRPH scratch');
  Check(Long(Context, IwlAt_iwl_context_info_v2_prph_scratch_size) = IwlAt_iwl_prph_scratch_dram_fseq_img,
    'context info: the PRPH scratch''s size ends before the FSEQ map (no external FSEQ)');
  Check((Long(Context, IwlAt_iwl_context_info_v2_version) = 0) and (Long(Context, IwlAt_iwl_context_info_v2_config) = 0),
    'context info: version, size and config left zero as iwlwifi leaves them');
end;

procedure CheckScratchHeader(const Scratch: array of Byte; FreeRing: QWord);
begin
  Check(Half(Scratch, IwlAt_iwl_prph_scratch_ctrl_cfg_version_mac_id) = $0420,
    'PRPH scratch: mac_id the hardware revision''s low word');
  Check(Half(Scratch, IwlAt_iwl_prph_scratch_ctrl_cfg_version_size) = IwlSize_iwl_prph_scratch div 4,
    'PRPH scratch: size in words of the whole structure');
  Check(Long(Scratch, IwlAt_iwl_prph_scratch_ctrl_cfg_control_control_flags) = $000F0000,
    'PRPH scratch: 4 KiB buffers, completion descriptors, 256-byte TFDs');
  Check(Long(Scratch, IwlAt_iwl_prph_scratch_ctrl_cfg_control_control_flags_ext) = 0,
    'PRPH scratch: no extended flags (no external FSEQ)');
  Check(Quad(Scratch, IwlAt_iwl_prph_scratch_ctrl_cfg_rbd_cfg_free_rbd_addr) = FreeRing,
    'PRPH scratch: the free receive-descriptor ring');
  Check(Quad(Scratch, IwlAt_iwl_prph_scratch_ctrl_cfg_step_cfg) = 0, 'PRPH scratch: no step configuration');
end;

procedure TestScratch(const Folder: string);
var
  Scratch: array[0..PrphScratchBytes - 1] of Byte;
  Image: ^TFirmwareImage;
  Addresses: array[0..MaximumSections - 1] of QWord;
  Stream: TFileStream;
  Data: TBytes;
  Path: string;
  Index: Integer;
  Placed: Boolean;
begin
  Check(PrphScratchBytes = IwlSize_iwl_prph_scratch, 'PRPH scratch: 1724 bytes as iwl_prph_scratch');
  Check((ScratchUmacImages = IwlAt_iwl_prph_scratch_dram_common_umac_img) and
    (ScratchLmacImages = IwlAt_iwl_prph_scratch_dram_common_lmac_img) and
    (ScratchVirtualImages = IwlAt_iwl_prph_scratch_dram_common_virtual_img),
    'PRPH scratch: the UMAC, LMAC and paging maps where the C layout has them');
  Check((ScratchPnvmBase = IwlAt_iwl_prph_scratch_ctrl_cfg_pnvm_cfg_pnvm_base_addr) and
    (ScratchPnvmSize = IwlAt_iwl_prph_scratch_ctrl_cfg_pnvm_cfg_pnvm_size), 'PRPH scratch: the PNVM''s place');
  FillChar(Addresses, SizeOf(Addresses), 0);
  { A PNVM set by an earlier boot survives the rebuild. }
  FillChar(Scratch, SizeOf(Scratch), $EE);
  SetScratchPnvm(@Scratch[0], $0000000700006000, 55020);
  New(Image);
  FillChar(Image^, SizeOf(Image^), 0);
  BuildPrphScratch(@Scratch[0], $00000420, $0000000500004000, Image^, Addresses[0..0]);
  CheckScratchHeader(Scratch, $0000000500004000);
  Check((Quad(Scratch, ScratchPnvmBase) = $0000000700006000) and (Long(Scratch, ScratchPnvmSize) = 55020),
    'PRPH scratch: an earlier PNVM kept');
  Check((Scratch[ScratchUmacImages] = 0) and (Scratch[PrphScratchBytes - 1] = 0), 'PRPH scratch: the rest cleared');
  { The firmware's chunks, as iwl_pcie_init_fw_sec places them. }
  Path := IncludeTrailingPathDelimiter(Folder) + 'intel/iwlwifi/iwlwifi-ty-a0-gf-a0-89.ucode';
  if not FileExists(Path) then
  begin
    WriteLn('note: ', Path, ' is not there; the chunk placement checks are skipped');
    Dispose(Image);
    Exit;
  end;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  ParseFirmwareFile(@Data[0], Length(Data), Image^);
  Check(Image^.Valid and (Image^.LmacCount = 15) and (Image^.UmacCount = 16) and (Image^.PagingCount = 25),
    'ty-a0-gf-a0-89: 15 LMAC, 16 UMAC, 25 paging chunks');
  for Index := 0 to Image^.SectionCount - 1 do
    Addresses[Index] := QWord($100000000) + QWord(Index) * $10000;
  BuildPrphScratch(@Scratch[0], $00000420, $0000000500004000, Image^, Addresses[0..Image^.SectionCount - 1]);
  Placed := True;
  for Index := 0 to Image^.LmacCount - 1 do
    Placed := Placed and (Quad(Scratch, ScratchLmacImages + Index * 8) = Addresses[Index]);
  for Index := 0 to Image^.UmacCount - 1 do
    Placed := Placed and (Quad(Scratch, ScratchUmacImages + Index * 8) = Addresses[Image^.LmacCount + 1 + Index]);
  for Index := 0 to Image^.PagingCount - 1 do
    Placed := Placed and (Quad(Scratch, ScratchVirtualImages + Index * 8) =
      Addresses[Image^.LmacCount + Image^.UmacCount + 2 + Index]);
  Check(Placed, 'ty-a0-gf-a0-89: every chunk in its map, the separators skipped');
  Check((Quad(Scratch, ScratchLmacImages + Image^.LmacCount * 8) = 0) and
    (Quad(Scratch, ScratchUmacImages + Image^.UmacCount * 8) = 0) and
    (Quad(Scratch, ScratchVirtualImages + Image^.PagingCount * 8) = 0), 'ty-a0-gf-a0-89: the maps end there');
  Check((Image^.Sections[0].Offset = $00440000) and (Image^.Sections[Image^.LmacCount + 1].Offset = $80440000),
    'ty-a0-gf-a0-89: the LMAC map starts at the LMAC''s first chunk, the UMAC map at the UMAC''s');
  CheckScratchHeader(Scratch, $0000000500004000);
  Dispose(Image);
end;

procedure TestAlive;
var
  Notification: array[0..151] of Byte;
  Info: TAliveInfo;
begin
  Check((AliveLmacErrorTable = IwlAt_iwl_alive_ntf_lmac_data_0_dbg_ptrs_error_event_table_ptr) and
    (AliveUmacErrorTable = IwlAt_iwl_alive_ntf_umac_data_dbg_ptrs_error_info_addr) and
    (AliveSkuId = IwlAt_iwl_alive_ntf_sku_id) and (AliveBytesWithSku = IwlAt_iwl_alive_ntf_imr),
    'ALIVE: the error tables and SKU id where alive.h has them');
  FillChar(Notification, SizeOf(Notification), 0);
  Notification[0] := $FE;
  Notification[1] := $CA;
  Notification[AliveLmacErrorTable] := $00;
  Notification[AliveLmacErrorTable + 1] := $6A;
  Notification[AliveLmacErrorTable + 2] := $40;
  Notification[AliveUmacErrorTable + 1] := $C8;
  Notification[AliveUmacErrorTable + 2] := $47;
  Notification[AliveUmacErrorTable + 3] := $C0;
  Notification[AliveSkuId] := 1;
  Notification[AliveSkuId + 4] := 2;
  Notification[AliveSkuId + 8] := 3;
  Check(DecodeAlive(@Notification[0], IwlSize_iwl_alive_ntf_v7, Info), 'ALIVE v6 (144 bytes) decodes');
  Check(Info.Status = AliveStatusOk, 'ALIVE: status 0xCAFE');
  Check(Info.LmacErrorTable = $00406A00, 'ALIVE: the LMAC error table');
  Check(Info.UmacErrorTable = $0047C800, 'ALIVE: the UMAC error table without its cache bits');
  Check((Info.SkuId[0] = 1) and (Info.SkuId[1] = 2) and (Info.SkuId[2] = 3), 'ALIVE: the SKU id');
  Check(not DecodeAlive(@Notification[0], 40, Info), 'ALIVE: a short one is refused');
end;

procedure TestBootRegisters;
var
  Ltr: LongWord;
begin
  { iwl_pcie_set_ltr: no-snoop and snoop requested, scale 2 (1 us), 250. }
  Ltr := $80000000 or (2 shl 26) or (250 shl 16) or $00008000 or (2 shl 10) or 250;
  Check(LtrBootValue = Ltr, 'the boot LTR is iwlwifi''s 250 us');
  Check((CsrLtrLongValueAd = $0D4) and (CsrLtrLastMessage = $0DC), 'CSR_LTR_LONG_VAL_AD and CSR_LTR_LAST_MSG');
  Check(RfhFreeWriteIndex = $1C80, 'RFH_Q0_FRBDCB_WIDX_TRG');
  Check((PrphUmacChicken = $A05C00) and (ChickenMsixEnable = $02000000) and (ChickenMsiEnable = $01000000),
    'UREG_CHICK and its MSI and MSI-X bits');
  Check((InterruptAlive = MsixHardwareAlive) and (MsixHardwareIml = 2), 'ALIVE is bit 0 in CSR_INT and MSI-X alike');
  Check((CsrMailboxSet = $088) and (MailboxOsAlive = $20) and (CsrGio = $03C) and (GioL0sDisabled = 2),
    'CSR_MBOX_SET_REG OS_ALIVE and CSR_GIO_REG L0S_DISABLED');
end;

procedure TestIntelBoot(const Folder: string);
begin
  TestContextInfo;
  TestScratch(Folder);
  TestAlive;
  TestBootRegisters;
end;

end.
