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
  A 6 GHz access point's power type and transmit power envelope as
  mac80211 keeps them for its link (mlme.c ieee80211_prep_channel:
  ieee80211_ap_power_type from the HE operation's 6 GHz control field;
  parse.c ieee80211_parse_tpe for each Transmit Power Envelope element;
  ieee80211_rearrange_tpe putting the PSD values in the order of the
  channel used), and what iwlmvm makes of them for
  AP_TX_POWER_CONSTRAINTS_CMD (iwl_mvm_tpe_sta_cmd_data: per entry the
  smaller of the local and the regulatory client value, the default
  category only). The channel used is the access point's.
  Pure: the host test checks it.
}
unit IntelWireless.PowerEnvelope;

{$mode objfpc}
{$pointermath on}

interface

uses
  IntelWireless.DeviceCommands;

const
  { enum ieee80211_ap_reg_power. }
  ApPowerUnset = 0;
  ApPowerLowPowerIndoor = 1;
  ApPowerStandard = 2;
  ApPowerVeryLow = 3;
  ElementTransmitPowerEnvelope = 195;

{ The power type of the HE operation element (an ElementExtension, id
  36) in Elements; ApPowerUnset without its 6 GHz information. }
function AccessPointPowerType(Elements: PByte; Length: Integer): Byte;
{ The command's values for a station: the type (power type - 1) and the
  envelope on the channel of Width MHz centred at Center whose primary
  20 MHz channel is at Primary. False when the power type is unset (no
  command then). }
function StationTxPowerConstraints(Elements: PByte; Length: Integer; Primary, Width, Center: LongWord;
  out Constraints: TTxPowerConstraints): Boolean;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.PeerCapabilities;

const
  NoConstraint = 127;
  InterpretLocalEirp = 0;
  InterpretLocalPsd = 1;
  InterpretClientEirp = 2;
  InterpretClientPsd = 3;

type
  TParsedPower = record
    Valid: Boolean;
    N: Integer;
    Power: array[0..15] of ShortInt;
  end;

  TParsedEnvelope = record
    { [interpretation 0-3, category 0-1] }
    Entries: array[0..3, 0..1] of TParsedPower;
  end;

function AccessPointPowerType(Elements: PByte; Length: Integer): Byte;
var
  Body: PByte;
  Size, Position: Integer;
  Parameters: LongWord;
begin
  Result := ApPowerUnset;
  if not FindElement(Elements, Length, 255, 36, Body, Size) or (Size < 6) then
    Exit;
  Parameters := Body[0] or (LongWord(Body[1]) shl 8) or (LongWord(Body[2]) shl 16);
  if (Parameters and $00020000) = 0 then
    Exit;
  Position := 6;
  if (Parameters and $00004000) <> 0 then
    Inc(Position, 3);
  if (Parameters and $00008000) <> 0 then
    Inc(Position, 1);
  if Position + 5 > Size then
    Exit;
  case (Body[Position + 1] and $78) shr 3 of
    0, 3: Result := ApPowerLowPowerIndoor;
    1, 4, 8: Result := ApPowerStandard;
    2: Result := ApPowerVeryLow;
  end;
end;

procedure ParseEnvelope(Body: PByte; Size: Integer; var Envelope: TParsedEnvelope);
var
  Count, Interpret, Category, N, K, Index: Integer;
  Entry: ^TParsedPower;
begin
  { ieee80211_valid_tpe_element. }
  if Size < 1 then
    Exit;
  Count := Body[0] and 7;
  Interpret := (Body[0] shr 3) and 7;
  Category := (Body[0] shr 6) and 3;
  if (Category > 1) or (Interpret > 3) then
    Exit;
  Entry := @Envelope.Entries[Interpret, Category];
  if (Interpret = InterpretLocalEirp) or (Interpret = InterpretClientEirp) then
  begin
    if (Count > 3) or (Size < 1 + Count + 1) then
      Exit;
    Entry^.Valid := True;
    for Index := 0 to Count do
      Entry^.Power[Index] := ShortInt(Body[1 + Index]);
    { 320 MHz separately. }
    if (Count = 3) and (Size > 1 + Count + 1) then
      Entry^.Power[4] := ShortInt(Body[5]);
    Exit;
  end;
  if Count > 4 then
    Exit;
  if Count = 0 then
    N := 1
  else
    N := 1 shl (Count - 1);
  if Size < 1 + N then
    Exit;
  Entry^.Valid := True;
  if Count = 0 then
  begin
    for Index := 0 to 15 do
      Entry^.Power[Index] := ShortInt(Body[1]);
    Entry^.N := 0;
    Exit;
  end;
  for Index := 0 to N - 1 do
    Entry^.Power[Index] := ShortInt(Body[1 + Index]);
  Entry^.N := N;
  if Size > 1 + N then
  begin
    K := Body[1 + N] and $0F;
    if K > 16 - N then
      K := 16 - N;
    if 2 + N + K > Size then
      K := Size - 2 - N;
    for Index := 0 to K - 1 do
      Entry^.Power[N + Index] := ShortInt(Body[2 + N + Index]);
  end;
end;

{ ieee80211_rearrange_tpe_psd with the channel used the access point's:
  the element's order (the N entries of the primary's part, then the
  others) into the channel's order. }
procedure RearrangePsd(var Entry: TParsedPower; Primary, Width, Center: LongWord);
var
  Have, Offset, Index, Subchannel: Integer;
  Ordered: array[0..15] of ShortInt;
begin
  if not Entry.Valid or (Entry.N = 0) then
    Exit;
  Have := Width div 20;
  if (Have < 1) or (Have > 16) then
    Exit;
  Offset := 0;
  if Entry.N < Have then
  begin
    Subchannel := (Integer(Primary) - (Integer(Center) - Integer(Width) div 2)) div 20;
    if (Subchannel >= 0) and (Subchannel < Have) then
      Offset := (Subchannel div Entry.N) * Entry.N;
  end;
  for Index := 0 to Have - 1 do
    if Index < Offset then
      Ordered[Index] := Entry.Power[Index + Entry.N]
    else if Index < Offset + Entry.N then
      Ordered[Index] := Entry.Power[Index - Offset]
    else
      Ordered[Index] := Entry.Power[Index];
  for Index := 0 to 15 do
    if Index < Have then
      Entry.Power[Index] := Ordered[Index]
    else
      Entry.Power[Index] := NoConstraint;
end;

function Smaller(A, B: ShortInt): ShortInt;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function StationTxPowerConstraints(Elements: PByte; Length: Integer; Primary, Width, Center: LongWord;
  out Constraints: TTxPowerConstraints): Boolean;
var
  Envelope: TParsedEnvelope;
  PowerType: Byte;
  Offset, Size, Interpret, Category, Index: Integer;
begin
  FillChar(Constraints, SizeOf(Constraints), 0);
  for Index := 0 to 4 do
    Constraints.Eirp[Index] := NoTransmitPowerLimit;
  for Index := 0 to 15 do
    Constraints.Psd[Index] := NoTransmitPowerLimit;
  PowerType := AccessPointPowerType(Elements, Length);
  Result := PowerType <> ApPowerUnset;
  if not Result then
    Exit;
  Constraints.ApType := PowerType - 1;
  FillChar(Envelope, SizeOf(Envelope), 0);
  for Interpret := 0 to 3 do
    for Category := 0 to 1 do
      for Index := 0 to 15 do
        Envelope.Entries[Interpret, Category].Power[Index] := NoConstraint;
  Offset := 0;
  while (Elements <> nil) and (Offset + 2 <= Length) do
  begin
    Size := Elements[Offset + 1];
    if Offset + 2 + Size > Length then
      Break;
    if Elements[Offset] = ElementTransmitPowerEnvelope then
      ParseEnvelope(@Elements[Offset + 2], Size, Envelope);
    Inc(Offset, 2 + Size);
  end;
  for Category := 0 to 1 do
  begin
    RearrangePsd(Envelope.Entries[InterpretLocalPsd, Category], Primary, Width, Center);
    RearrangePsd(Envelope.Entries[InterpretClientPsd, Category], Primary, Width, Center);
  end;
  for Index := 0 to 15 do
    Constraints.Psd[Index] := Smaller(Envelope.Entries[InterpretLocalPsd, 0].Power[Index],
      Envelope.Entries[InterpretClientPsd, 0].Power[Index]);
  for Index := 0 to 4 do
    Constraints.Eirp[Index] := Smaller(Envelope.Entries[InterpretLocalEirp, 0].Power[Index],
      Envelope.Entries[InterpretClientEirp, 0].Power[Index]);
end;

end.
