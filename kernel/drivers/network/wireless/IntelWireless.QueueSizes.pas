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
  Transmit queue sizes as iwlwifi picks them (fw/api/txq.h, mvm/sta.c
  iwl_mvm_tvqm_enable_txq and iwl_mvm_get_queue_size): 256 entries for a
  station's TID, 1024 when it has HE (a 256-frame block-ack window), the
  management TID's IWL_MGMT_QUEUE_SIZE (16) raised to the AX210
  family's min_txq_size (128); an access point's multicast station 16.
  The byte-count table holds 1024 entries, the most a queue can have.
  Pure: the host test checks it.
}
unit IntelWireless.QueueSizes;

{$mode objfpc}

interface

const
  DefaultQueueSize = 256;
  HighEfficiencyQueueSize = 1024;
  ManagementQueueSize = 16;
  MinimumQueueSize = 128;
  MaximumQueueSize = 1024;

{ iwl_mvm_get_queue_size: a station's TID queue (1024 with HE). }
function StationQueueSize(HighEfficiency: Boolean): Integer;
{ The management TID's: max(IWL_MGMT_QUEUE_SIZE, min_txq_size). }
function ManagementTidQueueSize: Integer;
{ SCD_QUEUE_CONFIG's cb_size: TFD_QUEUE_CB_SIZE, log2(Size) - 3. }
function QueueSizeCode(Size: Integer): LongWord;

implementation

function StationQueueSize(HighEfficiency: Boolean): Integer;
begin
  if HighEfficiency then
    Result := HighEfficiencyQueueSize
  else
    Result := DefaultQueueSize;
end;

function ManagementTidQueueSize: Integer;
begin
  Result := ManagementQueueSize;
  if Result < MinimumQueueSize then
    Result := MinimumQueueSize;
end;

function QueueSizeCode(Size: Integer): LongWord;
begin
  Result := 0;
  while (Size > 1) do
  begin
    Size := Size shr 1;
    Inc(Result);
  end;
  Dec(Result, 3);
end;

end.
