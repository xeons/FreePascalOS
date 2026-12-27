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
  rtw_ops_flush for every queue: out of deep PS, then the PCIe rings
  (rtw_pci_flush_queues: the hardware's read pointer up to ours, 30
  polls of 1 us, not the beacon, H2C and high queues) and the MAC's
  priority queues (rtw_mac_flush_queues: the reserved pages all free
  again, 5 polls of 20 ms; prioq_addrs_8821c, 16-bit counts). Frames
  still queued are not dropped (drop false), as mac80211's scan asks.
}
unit RealtekWirelessAc.Flush;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ Passive level (it sleeps). }
procedure FlushTransmitQueues(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.PowerSave;

const
  { The priority queues' reserved and available page counts: EXTRA,
    LOW, NORMAL, HIGH. }
  PriorityQueueRegisters: array[0..3] of LongWord = (RegFifopageInfo4, RegFifopageInfo2, RegFifopageInfo3,
    RegFifopageInfo1);

procedure FlushTransmitQueues(Device: PAcDevice);
var
  Queue, Poll: Integer;
  Ring: PAcTransmitRing;
begin
  if not Device^.Running then
    Exit;
  LeaveDeep(Device);
  for Queue := 0 to TransmitQueueCount - 1 do
  begin
    if (Queue = RtwTxQueueBcn) or (Queue = RtwTxQueueH2c) or (Queue = RtwTxQueueHi0) then
      Continue;
    Ring := @Device^.Rings[Queue];
    for Poll := 1 to 30 do
    begin
      { __pci_get_hw_tx_ring_rp. }
      if (Read16(Device, Ring^.IndexRegister + 2) and TrxBdIdxMask) = Ring^.WritePointer then
        Break;
      WaitMicroseconds(1);
    end;
  end;
  for Queue := 0 to High(PriorityQueueRegisters) do
    for Poll := 1 to 5 do
    begin
      if Read16(Device, PriorityQueueRegisters[Queue]) = Read16(Device, PriorityQueueRegisters[Queue] + 2) then
        Break;
      WaitMilliseconds(20);
    end;
end;

end.
