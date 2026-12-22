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
  The ring arithmetic of iwlwifi's PCIe transport for the AX210 family
  (pcie/gen1_2/rx.c, tx.c, tx-gen2.c, internal.h, iwl-trans.h), pure for
  the host test:
    a receive buffer (iwl_pcie_rx_handle_rb, rx.c:1299): the packet at
      its start - from the AX210 family on the firmware puts one packet
      in a buffer and the loop ends after it (rx.c:1416); the end
      marker FH_RSCSR_FRAME_INVALID (rx.c:1330); the length word's 14
      bits plus the status word, at least a packet header and, 64-byte
      aligned, within the buffer (rx.c:1352-1357);
    a completion descriptor (iwl_rx_completion_desc, internal.h:96): the
      buffer's id at 4, the flags at 6 (iwl_pcie_get_rxb, rx.c:1471):
      a packet the firmware spread over several buffers is not taken,
      neither that buffer nor the ones after it up to the last
      fragment (rx.c:1544-1563);
    the transmit reclaim (iwl_pcie_reclaim, tx.c:2343): the firmware's
      SSN taken modulo the queue's window (iwl_txq_get_cmd_index,
      internal.h:764), the entries from the read pointer up to it
      freed, nothing when the entry before it is not in use
      (iwl_txq_used, tx.c:1060);
    the room left (iwl_txq_space, tx-gen2.c:527).
}
unit IntelWireless.RingIndices;

{$mode objfpc}
{$pointermath on}

interface

const
  { iwl-trans.h:63-65. }
  ReceiveFrameSizeMask = $3FFF;
  ReceiveFrameInvalid = $55550000;
  ReceiveFrameAlign = 64;
  { sizeof(struct iwl_rx_packet): the length word and the command
    header. }
  ReceivePacketHeaderBytes = 8;
  { iwl_rx_completion_desc (internal.h:96) and IWL_RX_CD_FLAGS_FRAGMENTED
    (internal.h:87). }
  CompletionDescriptorBytes = 32;
  CompletionBufferIdOffset = 4;
  CompletionFlagsOffset = 6;
  CompletionFlagFragmented = $01;
  { The AX210 family's max_tfd_queue_size (cfg/ax210.c): the write and
    read pointers count modulo 2^16. }
  TfdQueueSizeMaximum = 65536;

{ The packet at the start of a receive buffer of BufferBytes: its length
  without the status word (what iwl_rx_packet_len gives), False for the
  end marker or a length that does not fit. }
function ReceiveBufferPacket(Buffer: PByte; BufferBytes: Integer; out PacketLength: Integer): Boolean;

{ iwl_pcie_rx_handle for one completion descriptor: True when its buffer
  is to be handled; NextIsFragment carries rxq->next_rb_is_fragment from
  one descriptor to the next. }
function TakeCompletedBuffer(Descriptor: PByte; var NextIsFragment: Boolean): Boolean;

{ iwl_txq_used: whether Index (taken modulo WindowSize) lies between the
  read and write pointers. }
function EntryInUse(Index, ReadPointer, WritePointer: LongWord; WindowSize: Integer): Boolean;
{ iwl_pcie_reclaim: the entries an SSN of the firmware frees from
  ReadPointer: 0 when it is the read pointer's entry already, -1 when
  the entry before it is not in use (the firmware's index is out of
  range; nothing is freed). }
function ReclaimCount(ReadPointer, WritePointer, Ssn: Word; WindowSize: Integer): Integer;
{ iwl_txq_space: the entries still free. }
function QueueSpace(ReadPointer, WritePointer: Word; WindowSize: Integer): Integer;

implementation

function ReceiveBufferPacket(Buffer: PByte; BufferBytes: Integer; out PacketLength: Integer): Boolean;
var
  Word0: LongWord;
  Aligned: Integer;
begin
  PacketLength := 0;
  Result := False;
  if BufferBytes < ReceivePacketHeaderBytes then
    Exit;
  Word0 := Buffer[0] or (LongWord(Buffer[1]) shl 8) or (LongWord(Buffer[2]) shl 16) or (LongWord(Buffer[3]) shl 24);
  if Word0 = ReceiveFrameInvalid then
    Exit;
  PacketLength := Word0 and ReceiveFrameSizeMask;
  { len += sizeof(u32); offset += ALIGN(len, FH_RSCSR_FRAME_ALIGN);
    if (len < sizeof(*pkt) || offset > max_len) break. }
  Aligned := (PacketLength + 4 + ReceiveFrameAlign - 1) and not (ReceiveFrameAlign - 1);
  Result := (PacketLength + 4 >= ReceivePacketHeaderBytes) and (Aligned <= BufferBytes);
end;

function TakeCompletedBuffer(Descriptor: PByte; var NextIsFragment: Boolean): Boolean;
var
  Join: Boolean;
begin
  Join := (Descriptor[CompletionFlagsOffset] and CompletionFlagFragmented) <> 0;
  Result := not (Join or NextIsFragment);
  if not Result then
    NextIsFragment := Join;
end;

function EntryInUse(Index, ReadPointer, WritePointer: LongWord; WindowSize: Integer): Boolean;
var
  Entry, ReadIndex, WriteIndex: LongWord;
begin
  Entry := Index and LongWord(WindowSize - 1);
  ReadIndex := ReadPointer and LongWord(WindowSize - 1);
  WriteIndex := WritePointer and LongWord(WindowSize - 1);
  if WriteIndex >= ReadIndex then
    Result := (Entry >= ReadIndex) and (Entry < WriteIndex)
  else
    Result := not ((Entry < ReadIndex) and (Entry >= WriteIndex));
end;

function ReclaimCount(ReadPointer, WritePointer, Ssn: Word; WindowSize: Integer): Integer;
var
  TfdNumber, ReadIndex, LastToFree: Integer;
begin
  TfdNumber := Ssn and (WindowSize - 1);
  ReadIndex := ReadPointer and (WindowSize - 1);
  if ReadIndex = TfdNumber then
    Exit(0);
  { iwl_txq_dec_wrap: the last entry freed is the one before tfd_num. }
  LastToFree := (TfdNumber - 1) and (TfdQueueSizeMaximum - 1);
  if not EntryInUse(LastToFree, ReadPointer, WritePointer, WindowSize) then
    Exit(-1);
  Result := (TfdNumber - ReadIndex) and (WindowSize - 1);
end;

function QueueSpace(ReadPointer, WritePointer: Word; WindowSize: Integer): Integer;
var
  Maximum, Used: Integer;
begin
  { n_window is below max_tfd_queue_size: no entry is kept back. }
  if WindowSize < TfdQueueSizeMaximum then
    Maximum := WindowSize
  else
    Maximum := TfdQueueSizeMaximum - 1;
  Used := (Integer(WritePointer) - Integer(ReadPointer)) and (TfdQueueSizeMaximum - 1);
  if Used > Maximum then
    Exit(0);
  Result := Maximum - Used;
end;

end.
