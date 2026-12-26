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
  The USB-C DisplayPort paths of a DCN 3.1 display (Linux 7.3.7's
  dc/dio/dcn31/dcn31_dio_link_encoder.c, MIT): an encoder whose VBIOS
  caps record says USB-C (DP_IS_USB_C) is in DP alternate mode when
  DMCUB's TRANSMITTER_QUERY_DP_ALT says DP alt is not disabled
  (dcn31_link_encoder_is_in_alt_mode), and its link is capped at two
  lanes when the PHY also carries USB 3 and is not in DP4 mode
  (dcn31_link_encoder_get_max_link_cap). The query is used when the DCN
  is 3.1.5 or later or DMCUB's firmware is not 4.0.0 to 4.0.10
  (has_query_dp_alt); before that the RDPCSTX_PHY_CNTL6 bits
  (DPALT_DISABLE bit 17, DPALT_DP4 bit 16), which DCN 3.1.4's register
  list does not map, so on Phoenix (the Framework 16) only DMCUB answers.

  The firmware's DMCUB runs here (the driver loads none), so its version
  is not known from a file: the query is used, and a DMCUB that does not
  answer leaves the path as not in alt mode, as Linux's does.

  The decisions, plain functions (make amdgpu-logic-test); AmdGpu.
  UsbcPorts asks DMCUB and logs.
}
unit AmdGpu.UsbcDpAlt;

{$mode objfpc}

interface

const
  RdpcsPhyDpAltDp4 = LongWord(1) shl 16;
  RdpcsPhyDpAltDisable = LongWord(1) shl 17;

type
  TAmdDpAltState = record
    Queried: Boolean;
    IsUsb: Boolean;
    IsDpAltDisable: Boolean;
    IsDp4: Boolean;
  end;

{ DMUB_FW_VERSION(major, minor, revision). }
function AmdDmubFirmwareVersion(Major, Minor, Revision: Byte): LongWord;
{ has_query_dp_alt; FirmwareVersion 0 when not known. }
function AmdHasQueryDpAlt(DcnMajor, DcnMinor, DcnRevision: Byte; FirmwareVersion: LongWord): Boolean;
function AmdUsbcInAltMode(IsUsbC: Boolean; constref State: TAmdDpAltState): Boolean;
{ The lane count after dcn31_link_encoder_get_max_link_cap. }
function AmdUsbcMaximumLanes(IsUsbC: Boolean; Lanes: LongInt; constref State: TAmdDpAltState): LongInt;
{ The legacy path's decisions from RDPCSTX_PHY_CNTL6. }
function AmdRdpcsInAltMode(PhyControl6: LongWord): Boolean;
function AmdRdpcsMaximumLanes(Lanes: LongInt; PhyControl6: LongWord): LongInt;

implementation

function AmdDmubFirmwareVersion(Major, Minor, Revision: Byte): LongWord;
begin
  Result := (LongWord(Major) shl 24) or (LongWord(Minor) shl 16) or (LongWord(Revision) shl 8);
end;

function AmdHasQueryDpAlt(DcnMajor, DcnMinor, DcnRevision: Byte; FirmwareVersion: LongWord): Boolean;
begin
  { dce_version >= DCN_VERSION_3_15. }
  if (DcnMajor > 3) or ((DcnMajor = 3) and (DcnMinor > 1)) or ((DcnMajor = 3) and (DcnMinor = 1) and
     (DcnRevision >= 5)) then
    Exit(True);
  Result := not ((FirmwareVersion >= AmdDmubFirmwareVersion(4, 0, 0)) and
    (FirmwareVersion <= AmdDmubFirmwareVersion(4, 0, 10)));
end;

function AmdUsbcInAltMode(IsUsbC: Boolean; constref State: TAmdDpAltState): Boolean;
begin
  Result := IsUsbC and State.Queried and not State.IsDpAltDisable;
end;

function AmdUsbcMaximumLanes(IsUsbC: Boolean; Lanes: LongInt; constref State: TAmdDpAltState): LongInt;
begin
  Result := Lanes;
  if not IsUsbC or not State.Queried then
    Exit;
  if not State.IsDpAltDisable and State.IsUsb and not State.IsDp4 and (Result > 2) then
    Result := 2;
end;

function AmdRdpcsInAltMode(PhyControl6: LongWord): Boolean;
begin
  Result := (PhyControl6 and RdpcsPhyDpAltDisable) = 0;
end;

function AmdRdpcsMaximumLanes(Lanes: LongInt; PhyControl6: LongWord): LongInt;
begin
  Result := Lanes;
  if ((PhyControl6 and RdpcsPhyDpAltDp4) = 0) and (Result > 2) then
    Result := 2;
end;

end.
