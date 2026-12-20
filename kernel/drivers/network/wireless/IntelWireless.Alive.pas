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
  The ALIVE notification (fw/api/alive.h, iwl_alive_fn): the status
  (0xCAFE when the firmware is good), the LMAC's and UMAC's error-table
  addresses in the device's SRAM (the UMAC's with its cache-control bits
  cleared) and, from version 6 of the notification (iwl_alive_ntf_v7,
  144 bytes; v8 adds the platform id), the SKU id that picks the PNVM
  section. Pure.
}
unit IntelWireless.Alive;

{$mode objfpc}
{$pointermath on}

interface

const
  AliveStatusOk = $CAFE;
  AliveStatus = 0;
  AliveLmacErrorTable = 20;
  AliveUmacErrorTable = 108;
  AliveSkuId = 116;
  AliveBytesWithSku = 128;
  { Before the SKU id (iwl_alive_ntf_v3): one LMAC, the UMAC's table. }
  AliveMinimumBytes = 68;
  AliveV3UmacErrorTable = 60;
  { FW_ADDR_CACHE_CONTROL. }
  AliveAddressCacheBits = $C0000000;

type
  TAliveInfo = record
    Status: Word;
    LmacErrorTable: LongWord;
    UmacErrorTable: LongWord;
    SkuId: array[0..2] of LongWord;
  end;

{ False if the notification is too short to hold the tables. }
function DecodeAlive(Data: PByte; Length: Integer; out Info: TAliveInfo): Boolean;

implementation

function Long(Data: PByte; Offset: Integer): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function DecodeAlive(Data: PByte; Length: Integer; out Info: TAliveInfo): Boolean;
begin
  Info.Status := 0;
  Info.LmacErrorTable := 0;
  Info.UmacErrorTable := 0;
  Info.SkuId[0] := 0;
  Info.SkuId[1] := 0;
  Info.SkuId[2] := 0;
  Result := Length >= AliveMinimumBytes;
  if not Result then
    Exit;
  Info.Status := Data[AliveStatus] or (Word(Data[AliveStatus + 1]) shl 8);
  Info.LmacErrorTable := Long(Data, AliveLmacErrorTable);
  if Length >= AliveBytesWithSku then
  begin
    Info.UmacErrorTable := Long(Data, AliveUmacErrorTable) and not AliveAddressCacheBits;
    Info.SkuId[0] := Long(Data, AliveSkuId);
    Info.SkuId[1] := Long(Data, AliveSkuId + 4);
    Info.SkuId[2] := Long(Data, AliveSkuId + 8);
  end
  else
    Info.UmacErrorTable := Long(Data, AliveV3UmacErrorTable) and not AliveAddressCacheBits;
end;

end.
