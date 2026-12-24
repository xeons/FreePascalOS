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
  The adapter's memory let go (a driver's removal, the device stopped
  and its interrupt disconnected), as iwl_drv_stop's iwl_dealloc_ucode
  and the firmware release, and iwl_trans_pcie_free: the transmit queues
  (iwl_pcie_tx_free), the receive rings and buffers (iwl_pcie_rx_free),
  the context info and the boot's copies of the image and the PNVM
  (iwl_pcie_ctxt_info_free_paging, iwl_pcie_ctxt_info_gen3_free), and
  the registers unmapped (pci_iounmap).
}
unit IntelWireless.Teardown;

{$mode objfpc}

interface

uses
  IntelWireless.Operation;

procedure FreeIntelMemory(Device: PIntelDevice);

implementation

uses
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Io.Dma,
  Io.Firmware,
  IntelWireless.Transport;

procedure FreeBuffer(var Buffer: TDmaBuffer);
begin
  if Buffer.Address <> nil then
    FreeDmaBuffer(Buffer);
  Buffer.Address := nil;
end;

procedure FreeQueue(var Queue: TTransmitQueue);
var
  Index: Integer;
begin
  FreeBuffer(Queue.Ring);
  FreeBuffer(Queue.ByteCounts);
  if Queue.Slots <> nil then
  begin
    for Index := 0 to Queue.Capacity - 1 do
      FreeBuffer(Queue.Slots[Index]);
    FreeKernelMemory(Queue.Slots);
  end;
  Queue.Slots := nil;
  Queue.Capacity := 0;
  Queue.Size := 0;
  Queue.Active := False;
end;

procedure FreeTransport(Transport: PIntelTransport);
var
  Index: Integer;
begin
  FreeQueue(Transport^.CommandQueue);
  FreeBuffer(Transport^.FreeRing);
  FreeBuffer(Transport^.UsedRing);
  FreeBuffer(Transport^.Status);
  for Index := 0 to High(Transport^.Buffers) do
    FreeBuffer(Transport^.Buffers[Index]);
  FreeBuffer(Transport^.ContextInfo);
  FreeBuffer(Transport^.PrphScratch);
  FreeBuffer(Transport^.PrphInfo);
  FreeBuffer(Transport^.Iml);
  for Index := 0 to High(Transport^.Sections) do
    FreeBuffer(Transport^.Sections[Index]);
  for Index := 0 to High(Transport^.PnvmBuffers) do
    FreeBuffer(Transport^.PnvmBuffers[Index]);
  FreeBuffer(Transport^.PnvmDescriptors);
  if Transport^.Registers <> nil then
    UnmapDeviceMemory(Transport^.Registers, Transport^.RegistersBytes);
  Transport^.Registers := nil;
end;

procedure FreeIntelMemory(Device: PIntelDevice);
var
  Index: Integer;
begin
  FreeQueue(Device^.DataQueue);
  FreeQueue(Device^.ManagementQueue);
  FreeQueue(Device^.BroadcastQueue);
  FreeQueue(Device^.MulticastQueue);
  FreeQueue(Device^.AuxiliaryQueue);
  for Index := 0 to High(Device^.AccessPointStations) do
    FreeQueue(Device^.AccessPointStations[Index].Queue);
  FreeTransport(@Device^.Transport);
  if Device^.Capture <> nil then
    FreeKernelMemory(Device^.Capture);
  Device^.Capture := nil;
  if Device^.Image <> nil then
    FreeKernelMemory(Device^.Image);
  Device^.Image := nil;
  if Device^.FirmwareData <> nil then
    ReleaseFirmware(Device^.FirmwareData);
  Device^.FirmwareData := nil;
  if Device^.PnvmData <> nil then
    ReleaseFirmware(Device^.PnvmData);
  Device^.PnvmData := nil;
end;

end.
