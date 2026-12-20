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
  The structures the AX210 family's context-info boot reads from host
  memory (pcie/iwl-context-info-v2.h, ctxt-info-v2.c and ctxt-info.c's
  iwl_pcie_init_fw_sec), built here as bytes so the host test can check
  them against the C layout:

    - the PRPH scratch (iwl_prph_scratch, 1724 bytes): its version (the
      hardware revision's low word, the size in words), the control flags
      (4 KiB receive buffers, the completion-descriptor mode, 256-byte
      TFDs), the PNVM's place, the free receive-descriptor ring, and the
      firmware's LMAC, UMAC and paging chunks in DMA memory; the FSEQ
      part after them is not given, so the size handed over stops before
      it (1660 bytes);
    - the context info (iwl_context_info_v2, 104 bytes): the PRPH info
      page, the completion ring's index, the dummy transfer-ring and
      completion-ring tail arrays in the PRPH info page's second half, the
      command ring and the completion ring with their sizes (log2 of the
      entries, the command ring's less 3), the PRPH scratch and its size.

  Pure: the transport passes the device addresses.
}
unit IntelWireless.ContextInfo;

{$mode objfpc}
{$pointermath on}

interface

uses
  IntelWireless.FirmwareFile;

const
  ContextInfoBytes = 104;
  PrphScratchBytes = 1724;
  PrphScratchBytesWithoutFseq = 1660;
  PrphInfoPageBytes = 4096;

  { iwl_prph_scratch's fields. }
  ScratchVersionMacId = 0;
  ScratchVersionVersion = 2;
  ScratchVersionSize = 4;
  ScratchControlFlags = 8;
  ScratchControlFlagsExtended = 12;
  ScratchPnvmBase = 16;
  ScratchPnvmSize = 24;
  ScratchFreeDescriptors = 48;
  ScratchUmacImages = 124;
  ScratchLmacImages = 124 + 64 * 8;
  ScratchVirtualImages = 124 + 128 * 8;
  ScratchDramEntries = 64;

  { iwl_prph_scratch_flags. }
  ControlRbSize4K = $00010000;
  ControlMtrMode = $00020000;
  ControlMtrFormat256 = $000C0000;

  { iwl_context_info_v2's fields. }
  ContextPrphInfo = 8;
  ContextCompletionHeadIndexes = 16;
  ContextTransferTailIndexes = 24;
  ContextCompletionTailIndexes = 32;
  ContextMessageTransferRing = 52;
  ContextMessageCompletionRing = 60;
  ContextMessageTransferRingSize = 68;
  ContextMessageCompletionRingSize = 70;
  ContextPrphScratch = 88;
  ContextPrphScratchSize = 96;

type
  TContextInfoAddresses = record
    PrphInfo: QWord;
    CompletionIndex: QWord;
    CommandRing: QWord;
    CompletionRing: QWord;
    FreeRing: QWord;
    PrphScratch: QWord;
    CommandRingEntries: LongWord;
    CompletionRingEntries: LongWord;
  end;

function Log2Of(Value: LongWord): LongWord;
{ The PRPH scratch, all but the PNVM's place (kept from a previous boot,
  as iwlwifi keeps it once loaded). SectionAddresses holds one device
  address per entry of Image.Sections (the separators' unused). }
procedure BuildPrphScratch(Scratch: PByte; HardwareRevision: LongWord; FreeRing: QWord; const Image: TFirmwareImage;
  const SectionAddresses: array of QWord);
procedure SetScratchPnvm(Scratch: PByte; Base: QWord; Size: LongWord);
procedure BuildContextInfo(Context: PByte; const Addresses: TContextInfoAddresses);

implementation

procedure Put16(Base: PByte; Offset: Integer; Value: Word);
begin
  PWord(Base + Offset)^ := Value;
end;

procedure Put32(Base: PByte; Offset: Integer; Value: LongWord);
begin
  PLongWord(Base + Offset)^ := Value;
end;

procedure Put64(Base: PByte; Offset: Integer; Value: QWord);
begin
  PQWord(Base + Offset)^ := Value;
end;

procedure Clear(Base: PByte; First, Count: Integer);
var
  Index: Integer;
begin
  for Index := First to First + Count - 1 do
    Base[Index] := 0;
end;

function Log2Of(Value: LongWord): LongWord;
begin
  Result := 0;
  while (LongWord(1) shl (Result + 1)) <= Value do
    Inc(Result);
end;

procedure BuildPrphScratch(Scratch: PByte; HardwareRevision: LongWord; FreeRing: QWord; const Image: TFirmwareImage;
  const SectionAddresses: array of QWord);
var
  Index, Source: Integer;
begin
  Clear(Scratch, 0, ScratchPnvmBase);
  Clear(Scratch, ScratchPnvmSize + 8, PrphScratchBytes - ScratchPnvmSize - 8);
  Put16(Scratch, ScratchVersionMacId, Word(HardwareRevision));
  Put16(Scratch, ScratchVersionVersion, 0);
  Put16(Scratch, ScratchVersionSize, PrphScratchBytes div 4);
  Put32(Scratch, ScratchControlFlags, ControlRbSize4K or ControlMtrMode or ControlMtrFormat256);
  Put32(Scratch, ScratchControlFlagsExtended, 0);
  Put64(Scratch, ScratchFreeDescriptors, FreeRing);
  { iwl_pcie_init_fw_sec: the LMAC chunks first in the file, the UMAC's
    after the CPU1/CPU2 separator, the paging after the second. }
  for Index := 0 to Image.LmacCount - 1 do
    if (Index < ScratchDramEntries) and (Index <= High(SectionAddresses)) then
      Put64(Scratch, ScratchLmacImages + Index * 8, SectionAddresses[Index]);
  for Index := 0 to Image.UmacCount - 1 do
  begin
    Source := Image.LmacCount + 1 + Index;
    if (Index < ScratchDramEntries) and (Source <= High(SectionAddresses)) then
      Put64(Scratch, ScratchUmacImages + Index * 8, SectionAddresses[Source]);
  end;
  for Index := 0 to Image.PagingCount - 1 do
  begin
    Source := Image.LmacCount + Image.UmacCount + 2 + Index;
    if (Index < ScratchDramEntries) and (Source <= High(SectionAddresses)) then
      Put64(Scratch, ScratchVirtualImages + Index * 8, SectionAddresses[Source]);
  end;
end;

procedure SetScratchPnvm(Scratch: PByte; Base: QWord; Size: LongWord);
begin
  Put64(Scratch, ScratchPnvmBase, Base);
  Put32(Scratch, ScratchPnvmSize, Size);
end;

procedure BuildContextInfo(Context: PByte; const Addresses: TContextInfoAddresses);
begin
  Clear(Context, 0, ContextInfoBytes);
  Put64(Context, ContextPrphInfo, Addresses.PrphInfo);
  Put64(Context, ContextCompletionHeadIndexes, Addresses.CompletionIndex);
  Put64(Context, ContextTransferTailIndexes, Addresses.PrphInfo + PrphInfoPageBytes div 2);
  Put64(Context, ContextCompletionTailIndexes, Addresses.PrphInfo + 3 * PrphInfoPageBytes div 4);
  Put64(Context, ContextMessageTransferRing, Addresses.CommandRing);
  Put64(Context, ContextMessageCompletionRing, Addresses.CompletionRing);
  { TFD_QUEUE_CB_SIZE and RX_QUEUE_CB_SIZE. }
  Put16(Context, ContextMessageTransferRingSize, Log2Of(Addresses.CommandRingEntries) - 3);
  Put16(Context, ContextMessageCompletionRingSize, Log2Of(Addresses.CompletionRingEntries));
  Put64(Context, ContextPrphScratch, Addresses.PrphScratch);
  Put32(Context, ContextPrphScratchSize, PrphScratchBytesWithoutFseq);
end;

end.
