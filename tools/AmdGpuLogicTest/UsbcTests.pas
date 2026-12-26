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
  The USB-C DisplayPort paths (AmdGpu.UsbcDpAlt, the encoder caps record
  in AmdGpu.DisplayObjects, DMCUB's TRANSMITTER_QUERY_DP_ALT in
  AmdGpu.DmcubCommands) against Linux 7.3.7's dcn31_dio_link_encoder.c,
  bios_parser2.c and dmub_cmd.h.
}
unit UsbcTests;

{$mode objfpc}

interface

procedure RunUsbcTests;

implementation

uses
  AmdTestSupport,
  AmdGpu.DisplayObjects,
  AmdGpu.DmcubCommands,
  AmdGpu.UsbcDpAlt;

procedure Put16(var Image: array of Byte; Offset: LongInt; Value: Word);
begin
  Image[Offset] := Value and $FF;
  Image[Offset + 1] := Value shr 8;
end;

procedure TestEncoderCaps;
const
  ObjectTable = $40;
var
  Image: array[0..511] of Byte;
  Paths: TAmdDisplayPaths;
begin
  FillChar(Image, SizeOf(Image), 0);
  Put16(Image, ObjectTable, 8 + 2 * 16);
  Image[ObjectTable + 2] := 1;
  Image[ObjectTable + 3] := 4;
  Image[ObjectTable + 6] := 2;
  { Path 0: a USB-C connector on UNIPHY C (UNIPHY1 enum 1), its encoder
    records at 0x80: an unrelated record, then the caps record. }
  Put16(Image, ObjectTable + 8, $3117);
  Put16(Image, ObjectTable + 8 + 2, $70);
  Put16(Image, ObjectTable + 8 + 4, $2120);
  Put16(Image, ObjectTable + 8 + 8, $80);
  Image[ObjectTable + $70] := $FF;
  Image[ObjectTable + $80] := 2;
  Image[ObjectTable + $81] := 5;
  Image[ObjectTable + $85] := 20;
  Image[ObjectTable + $86] := 6;
  Put16(Image, ObjectTable + $87, $0103);
  Image[ObjectTable + $8B] := $FF;
  { Path 1: a DP connector, caps without USB-C. }
  Put16(Image, ObjectTable + 24, $3113);
  Put16(Image, ObjectTable + 24 + 2, $70);
  Put16(Image, ObjectTable + 24 + 4, $211E);
  Put16(Image, ObjectTable + 24 + 8, $90);
  Image[ObjectTable + $90] := 20;
  Image[ObjectTable + $91] := 6;
  Put16(Image, ObjectTable + $92, $0003);
  Image[ObjectTable + $96] := $FF;
  Check(ParseAmdDisplayPaths(@Image[0], SizeOf(Image), ObjectTable, 0, 0, Paths), 'v1.4 table');
  Check(Paths.Paths[0].HasEncoderCaps and Paths.Paths[0].IsUsbC, 'the caps record says USB-C (0x100)');
  CheckNumber(Paths.Paths[0].EncoderCaps, $0103, 'encodercaps');
  CheckNumber(LongWord(Paths.Paths[0].Transmitter), 2, 'on UNIPHY C');
  Check(Paths.Paths[1].HasEncoderCaps and not Paths.Paths[1].IsUsbC, 'a DP encoder: not USB-C');
  Image[ObjectTable + 3] := 5;
  Check(ParseAmdDisplayPaths(@Image[0], SizeOf(Image), ObjectTable, 0, 0, Paths) and
    not Paths.Paths[0].HasEncoderCaps and not Paths.Paths[0].IsUsbC, 'v1.5: no encoder caps record (Linux''s NORECORD)');
end;

procedure TestDecisions;
var
  Command: TDmcubCommand;
  State: TAmdDpAltState;
  IsUsb, Disabled, Dp4: Boolean;
begin
  MakeDmcubQueryDpAltCommand(Command, 2);
  CheckNumber(Command[0], 128, 'DMUB_CMD__VBIOS');
  CheckNumber(Command[1], 26, 'TRANSMITTER_QUERY_DP_ALT');
  CheckNumber(Command[3], 4, 'payload bytes');
  CheckNumber(Command[4], 2, 'phy_id UNIPHY C');
  Command[5] := 1;
  Command[6] := 0;
  Command[7] := 0;
  ReadDmcubQueryDpAltReply(Command, IsUsb, Disabled, Dp4);
  Check(IsUsb and not Disabled and not Dp4, 'reply: USB with DP alt, two lanes');
  FillChar(State, SizeOf(State), 0);
  State.Queried := True;
  State.IsUsb := True;
  Check(AmdUsbcInAltMode(True, State), 'DP alt not disabled: in alt mode');
  CheckNumber(AmdUsbcMaximumLanes(True, 4, State), 2, 'USB 3 alongside, not DP4: two lanes');
  State.IsDp4 := True;
  CheckNumber(AmdUsbcMaximumLanes(True, 4, State), 4, 'DP4: four lanes');
  State.IsDp4 := False;
  State.IsUsb := False;
  CheckNumber(AmdUsbcMaximumLanes(True, 4, State), 4, 'no USB: four lanes');
  State.IsDpAltDisable := True;
  Check(not AmdUsbcInAltMode(True, State), 'DP alt disabled: not in alt mode');
  Check(not AmdUsbcInAltMode(False, State), 'not a USB-C PHY: never');
  CheckNumber(AmdUsbcMaximumLanes(False, 4, State), 4, 'not USB-C: the link cap as it is');
  Check(AmdHasQueryDpAlt(3, 1, 5, 0), 'DCN 3.1.5: the query');
  Check(not AmdHasQueryDpAlt(3, 1, 4, AmdDmubFirmwareVersion(4, 0, 10)), 'DCN 3.1.4, firmware 4.0.10: registers');
  Check(AmdHasQueryDpAlt(3, 1, 4, AmdDmubFirmwareVersion(4, 0, 11)), 'firmware 4.0.11: the query');
  Check(AmdHasQueryDpAlt(3, 1, 4, AmdDmubFirmwareVersion(8, 0, 0)), 'firmware 8.0: the query');
  Check(AmdRdpcsInAltMode(0) and not AmdRdpcsInAltMode(1 shl 17), 'RDPCS_PHY_DPALT_DISABLE');
  CheckNumber(AmdRdpcsMaximumLanes(4, 0), 2, 'no DPALT_DP4: two lanes');
  CheckNumber(AmdRdpcsMaximumLanes(4, 1 shl 16), 4, 'DPALT_DP4: four lanes');
end;

procedure RunUsbcTests;
begin
  TestEncoderCaps;
  TestDecisions;
end;

end.
