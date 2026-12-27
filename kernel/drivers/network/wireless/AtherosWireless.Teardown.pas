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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The adapter taken away (a driver's stop and removal), as
  ath10k_pci_remove does it after ath10k_core_unregister (whose
  ath10k_mac_unregister is the 802.11 layer's unregister, and its
  drv_stop ath10k_stop: ath10k_halt, then hif_power_down):
  ath10k_pci_free_irq and ath10k_pci_deinit_irq
  (AtherosWireless.Service's DisconnectAtherosInterrupt),
  ath10k_pci_release_resource (ath10k_pci_rx_retry_sync, the pipes'
  rings and buffers, ath10k_ce_free_pipe), ath10k_pci_release (BAR 0
  unmapped), and ath10k_core_destroy's and ath10k_core_unregister's
  ath10k_core_free_firmware_files and ath10k_core_free_board_files.
}
unit AtherosWireless.Teardown;

{$mode objfpc}

interface

uses
  AtherosWireless.Types;

{ ath10k_pci_release_resource and the HTT rings' memory: every DMA
  buffer and heap block the device took (the interrupt disconnected
  first, the target reset). }
procedure FreeAtherosMemory(Device: PAtherosDevice);
{ ath10k_core_free_firmware_files, ath10k_core_free_board_files. }
procedure FreeAtherosFirmwareFiles(Device: PAtherosDevice);

implementation

uses
  Memory.KernelHeap,
  Io.Dma,
  Io.Firmware,
  AtherosWireless.CopyEngine;

procedure FreeBuffer(var Buffer: TDmaBuffer);
begin
  if Buffer.Address <> nil then
    FreeDmaBuffer(Buffer);
  Buffer.Address := nil;
end;

procedure FreeBlock(var Block: Pointer);
begin
  if Block <> nil then
    FreeKernelMemory(Block);
  Block := nil;
end;

{ ath10k_ce_free_pipe for each, and the host's slots and bounce copies. }
procedure FreePipes(Device: PAtherosDevice);
var
  Engine, Chunk: Integer;
  Pipe: PAtherosPipe;
begin
  for Engine := 0 to HostCopyEngineCount - 1 do
  begin
    Pipe := @Device^.Pipes[Engine];
    FreeBuffer(Pipe^.SourceMemory);
    FreeBuffer(Pipe^.DestinationMemory);
    FreeBlock(Pointer(Pipe^.Source.Contexts));
    FreeBlock(Pointer(Pipe^.Destination.Contexts));
    for Chunk := 0 to Pipe^.SlotChunkCount - 1 do
      FreeBuffer(Pipe^.SlotChunks[Chunk]);
    Pipe^.SlotChunkCount := 0;
    FreeBuffer(Pipe^.Bounce);
  end;
  FreeBuffer(Device^.DiagMemory);
  FreeBuffer(Device^.BmiRequest);
  FreeBuffer(Device^.BmiResponse);
end;

procedure FreeAtherosMemory(Device: PAtherosDevice);
var
  Chunk: Integer;
begin
  FreePipes(Device);
  { ath10k_htt_rx_free. }
  FreeBuffer(Device^.RingMemory);
  FreeBuffer(Device^.AllocationIndexMemory);
  for Chunk := 0 to HttPoolChunks - 1 do
    FreeBuffer(Device^.HttChunks[Chunk]);
  FreeBlock(Pointer(Device^.RxFrame));
  FreeBlock(Pointer(Device^.RxChain));
  { ath10k_htt_tx_destroy. }
  for Chunk := 0 to High(Device^.TransmitMemory) do
    FreeBuffer(Device^.TransmitMemory[Chunk]);
  FreeBuffer(Device^.ControlMemory);
end;

procedure FreeAtherosFirmwareFiles(Device: PAtherosDevice);
begin
  if Device^.FirmwareData <> nil then
    ReleaseFirmware(Device^.FirmwareData);
  Device^.FirmwareData := nil;
  if Device^.BoardFile <> nil then
    ReleaseFirmware(Device^.BoardFile);
  Device^.BoardFile := nil;
  Device^.Board := nil;
end;

end.
