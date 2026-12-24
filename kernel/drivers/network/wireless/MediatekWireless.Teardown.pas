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
  The adapter's memory let go (a driver's removal, after its stop), as
  mt7921_pci_remove's mt76_connac2_tx_token_put, mt792x_dma_cleanup
  (mt76_dma_cleanup: every ring's descriptors and buffers) and
  mt76_free_device, and the firmware files and BAR 0 mapping that devm
  releases.
}
unit MediatekWireless.Teardown;

{$mode objfpc}

interface

uses
  MediatekWireless.Adapter;

procedure FreeMediatekAdapter(Adapter: PMediatekAdapter);

implementation

uses
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Io.Dma,
  Io.Firmware,
  MediatekWireless.Rings,
  MediatekWireless.Device;

procedure FreeDevice(Device: PMediatekDevice);
var
  Index: Integer;
begin
  if Device^.RingsAllocated then
  begin
    FreeRing(Device^.TransmitData, Device^.Dma);
    FreeRing(Device^.TransmitMcu, Device^.Dma);
    FreeRing(Device^.TransmitFirmware, Device^.Dma);
    FreeRing(Device^.ReceiveEvents, Device^.Dma);
    FreeRing(Device^.ReceiveEventsWa, Device^.Dma);
    FreeRing(Device^.ReceiveData, Device^.Dma);
    Device^.RingsAllocated := False;
  end;
  for Index := 0 to High(Device^.Tokens) do
    if Device^.Tokens[Index].Address <> nil then
    begin
      FreeDmaBuffer(Device^.Tokens[Index]);
      Device^.Tokens[Index].Address := nil;
    end;
  if Device^.Reassembly <> nil then
    FreeKernelMemory(Device^.Reassembly);
  Device^.Reassembly := nil;
  if Device^.Registers <> nil then
    UnmapDeviceMemory(Device^.Registers, Device^.RegistersBytes);
  Device^.Registers := nil;
end;

procedure FreeMediatekAdapter(Adapter: PMediatekAdapter);
begin
  FreeDevice(@Adapter^.Device);
  if Adapter^.ReorderPool <> nil then
    FreeKernelMemory(Adapter^.ReorderPool);
  Adapter^.ReorderPool := nil;
  if Adapter^.Scratch <> nil then
    FreeKernelMemory(Adapter^.Scratch);
  Adapter^.Scratch := nil;
  if Adapter^.PatchData <> nil then
    ReleaseFirmware(Adapter^.PatchData);
  Adapter^.PatchData := nil;
  if Adapter^.RamData <> nil then
    ReleaseFirmware(Adapter^.RamData);
  Adapter^.RamData := nil;
end;

end.
