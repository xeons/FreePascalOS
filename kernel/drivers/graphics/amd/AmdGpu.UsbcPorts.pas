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

  The decisions are AmdGpu.UsbcDpAlt's (make amdgpu-logic-test); the
  bring-up logs each USB-C path once ("[amdgpu] USB-C path UNIPHY C: DP
  alt mode, 4 lanes").
}
unit AmdGpu.UsbcPorts;

{$mode objfpc}

interface

uses
  AmdGpu.Device,
  AmdGpu.DisplayObjects,
  AmdGpu.UsbcDpAlt;

{ DMCUB's answer for a UNIPHY (0 = A); False if DMCUB did not answer. }
function QueryAmdDpAlt(Gpu: PAmdGpu; Transmitter: LongInt; out State: TAmdDpAltState): Boolean;
procedure LogAmdUsbcPaths(Gpu: PAmdGpu; constref Paths: TAmdDisplayPaths);

implementation

uses
  Runtime.Memory,
  Debug.Output,
  AmdGpu.Dmcub,
  AmdGpu.DmcubCommands;

function QueryAmdDpAlt(Gpu: PAmdGpu; Transmitter: LongInt; out State: TAmdDpAltState): Boolean;
var
  Command: TDmcubCommand;
begin
  ZeroMemory(@State, SizeOf(State));
  Result := False;
  if (Transmitter < 0) or not OpenAmdDmcub(Gpu) then
    Exit;
  MakeDmcubQueryDpAltCommand(Command, Byte(Transmitter));
  if not SendAmdDmcubCommandWithReply(Gpu, Command, 100) then
    Exit;
  ReadDmcubQueryDpAltReply(Command, State.IsUsb, State.IsDpAltDisable, State.IsDp4);
  State.Queried := True;
  Result := True;
end;

procedure LogAmdUsbcPaths(Gpu: PAmdGpu; constref Paths: TAmdDisplayPaths);
var
  States: array[0..MaximumAmdDisplayPaths - 1] of TAmdDpAltState;
  Index: LongInt;
  Any: Boolean;
begin
  Any := False;
  { Every query before the message opens. }
  for Index := 0 to Paths.Count - 1 do
  begin
    ZeroMemory(@States[Index], SizeOf(States[Index]));
    if Paths.Paths[Index].IsUsbC then
    begin
      QueryAmdDpAlt(Gpu, Paths.Paths[Index].Transmitter, States[Index]);
      Any := True;
    end;
  end;
  if not Any then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('amdgpu');
  DebugWriteLine('USB-C display paths');
  for Index := 0 to Paths.Count - 1 do
  begin
    if not Paths.Paths[Index].IsUsbC then
      Continue;
    DebugWrite('       UNIPHY ');
    if Paths.Paths[Index].Transmitter >= 0 then
      DebugWriteCharacter(Char(Ord('A') + Paths.Paths[Index].Transmitter))
    else
      DebugWrite('?');
    if not States[Index].Queried then
      DebugWriteLine(': DMCUB did not answer TRANSMITTER_QUERY_DP_ALT (not in alt mode)')
    else if AmdUsbcInAltMode(True, States[Index]) then
    begin
      DebugWrite(': DP alt mode, ');
      DebugWriteDecimal(AmdUsbcMaximumLanes(True, 4, States[Index]));
      DebugWriteLine(' lanes at most')
    end
    else
      DebugWriteLine(': not in DP alt mode');
  end;
  DebugEndMessage;
end;

end.
