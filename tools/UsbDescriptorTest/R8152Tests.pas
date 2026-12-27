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
  r8152 against Linux's own code: tools/R8152LinuxTrace runs Linux
  7.3.7's r8152.c (extracted, over a model of the chip) through probe,
  the PHY work, open, the link up at 100M, 1G and 2.5G and down after
  each, and close, writing every vendor request, sleep and event in
  order (r8152/CHIP.trace, one a chip family: RTL8152, RTL8153,
  RTL8153B, RTL8153C, RTL8156, RTL8156B, RTL8157, RTL8159). The Pascal
  routines (Drivers.R8152Setup and below) run the same scenario over a
  host that compares each request with the next line (value, index,
  size, the written bytes) and answers reads with the recorded bytes;
  each phase is compared on its own (a mismatch is reported with its
  line and the phase starts over at the next "P").

  Then the framing: rx_bottom's walk of an aggregate (both descriptor
  kinds, the checksum verdicts, a short or cut packet ending the walk)
  and r8152_tx_agg_fill's packing (alignment, both descriptors, the
  aggregate's size, the Dell TB16 rule); the pass-through address and
  the id table and version numbers the USB core's configuration choice
  uses.
}
unit R8152Tests;

{$mode objfpc}
{$pointermath on}

interface

procedure TestR8152;

implementation

uses
  SysUtils,
  Classes,
  Drivers.UsbDescriptors,
  Drivers.UsbNetFraming,
  Drivers.UsbVendorConfigurations,
  Drivers.R8152Registers,
  Drivers.R8152Access,
  Drivers.R8152Hardware,
  Drivers.R8152Chips,
  Drivers.R8152Setup,
  UsbTestChecks;

const
  TraceDirectory = 'tools/UsbDescriptorTest/r8152/';

type
  PReplay = ^TReplay;
  TReplay = record
    Name: string;
    Lines: TStringList;
    Position: Integer;
    Phase: string;
    { The phase's first mismatch was reported: the rest of it is not
      compared. }
    Failed: Boolean;
    Requests: Integer;
    Clock: QWord;
    Chip: PR8152;
  end;

function NextLine(Replay: PReplay): string;
begin
  if Replay^.Position < Replay^.Lines.Count then
    Result := Replay^.Lines[Replay^.Position]
  else
    Result := '';
end;

procedure Mismatch(Replay: PReplay; const Wanted, Got: string);
begin
  if Replay^.Failed then
    Exit;
  Replay^.Failed := True;
  Check(False, Format('r8152 %s, %s: line %d is "%s", the driver did %s', [Replay^.Name, Replay^.Phase,
    Replay^.Position + 1, Wanted, Got]));
end;

{ The next line, which must start with Kind; '' (and a mismatch) if not. }
function Take(Replay: PReplay; const Got: string): string;
begin
  Result := '';
  if Replay^.Failed then
    Exit;
  Result := NextLine(Replay);
  if (Result = '') or (Result[1] = 'P') then
  begin
    Mismatch(Replay, Result, Got);
    Exit('');
  end;
  Inc(Replay^.Position);
end;

procedure StartPhase(Replay: PReplay; const Phase: string);
var
  Index: Integer;
begin
  Replay^.Phase := Phase;
  Replay^.Failed := False;
  for Index := Replay^.Position to Replay^.Lines.Count - 1 do
    if Replay^.Lines[Index] = 'P ' + Phase then
    begin
      if Index <> Replay^.Position then
        Check(False, Format('r8152 %s: phase %s starts at line %d, the driver was at %d', [Replay^.Name, Phase,
          Index + 1, Replay^.Position + 1]));
      Replay^.Position := Index + 1;
      Exit;
    end;
  Check(False, Format('r8152 %s: no phase %s in the trace', [Replay^.Name, Phase]));
  Replay^.Failed := True;
end;

procedure Expect(Replay: PReplay; const Line: string);
var
  Seen: string;
begin
  if Replay^.Failed then
    Exit;
  Seen := NextLine(Replay);
  if Seen <> Line then
    Mismatch(Replay, Seen, '"' + Line + '"')
  else
    Inc(Replay^.Position);
end;

function HexBytes(Data: PByte; Size: Word): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Size - 1 do
    Result := Result + LowerCase(IntToHex(Data[Index], 2));
end;

function ReplayControl(Context: Pointer; RequestType: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
var
  Replay: PReplay;
  Head, Line, Recorded: string;
  Position: Integer;
begin
  Replay := PReplay(Context);
  Inc(Replay^.Requests);
  if RequestType = Rtl8152ReqtRead then
    Head := 'R'
  else
    Head := 'W';
  Head := Format('%s %s %s %d', [Head, LowerCase(IntToHex(Value, 4)), LowerCase(IntToHex(Index, 4)), Size]);
  Result := Size;
  if RequestType <> Rtl8152ReqtRead then
    Line := Head + ' ' + HexBytes(Data, Size)
  else
    Line := Head;
  Recorded := Take(Replay, '"' + Line + '"');
  if Recorded = '' then
  begin
    if RequestType = Rtl8152ReqtRead then
      for Position := 0 to Size - 1 do
        Data[Position] := 0;
    Exit;
  end;
  if RequestType = Rtl8152ReqtRead then
  begin
    if Copy(Recorded, 1, Length(Head) + 1) <> Head + ' ' then
    begin
      Dec(Replay^.Position);
      Mismatch(Replay, Recorded, '"' + Line + '"');
      for Position := 0 to Size - 1 do
        Data[Position] := 0;
      Exit;
    end;
    Recorded := Copy(Recorded, Length(Head) + 2, MaxInt);
    for Position := 0 to Size - 1 do
      Data[Position] := StrToInt('$' + Copy(Recorded, Position * 2 + 1, 2));
  end
  else if Recorded <> Line then
  begin
    Dec(Replay^.Position);
    Mismatch(Replay, Recorded, '"' + Line + '"');
  end;
end;

procedure ReplaySleepRange(Context: Pointer; Minimum, Maximum: LongWord);
var
  Replay: PReplay;
  Line, Recorded: string;
begin
  Replay := PReplay(Context);
  Line := Format('S %d %d', [Minimum, Maximum]);
  Recorded := Take(Replay, '"' + Line + '"');
  if (Recorded <> '') and (Recorded <> Line) then
  begin
    Dec(Replay^.Position);
    Mismatch(Replay, Recorded, '"' + Line + '"');
  end;
  Inc(Replay^.Clock, Maximum);
end;

procedure ReplaySleepMilliseconds(Context: Pointer; Milliseconds: LongWord);
begin
  ReplaySleepRange(Context, Milliseconds * 1000, Milliseconds * 1000);
end;

function ReplayMicroseconds(Context: Pointer): QWord;
begin
  Result := PReplay(Context)^.Clock;
end;

procedure Event(Context: Pointer; const What: string);
begin
  Expect(PReplay(Context), 'E ' + What);
end;

procedure ReplayEnableLpm(Context: Pointer);
begin
  Event(Context, 'enable lpm');
end;

procedure ReplayQueueReset(Context: Pointer);
begin
  Event(Context, 'queue reset');
end;

function ReplayStartRx(Context: Pointer): LongInt;
begin
  Event(Context, 'start rx');
  Result := 0;
end;

procedure ReplayStopRx(Context: Pointer);
begin
  Event(Context, 'stop rx');
end;

procedure ReplayStopTx(Context: Pointer);
begin
  Event(Context, 'drop tx');
end;

procedure ReplayCarrier(Context: Pointer; IsOn: Boolean);
begin
  if IsOn then
    Event(Context, 'carrier on')
  else
    Event(Context, 'carrier off');
end;

procedure ReplayApplyRxMode(Context: Pointer);
begin
  Rtl8152SetRxMode(PReplay(Context)^.Chip, False, False, nil, 0);
end;

procedure ReplayScheduleLinkChange(Context: Pointer);
begin
  Event(Context, 'schedule link work');
end;

function ReplayReadPassthruAddress(Context: Pointer; Path: PChar; IsString: Boolean; Length: LongWord;
  Address: PByte): Boolean;
begin
  Event(Context, 'acpi');
  Result := False;
end;

{ The harness's scenario (tools/R8152LinuxTrace/harness.c main). }
procedure RunScenario(const Name: string; UsbSpeed: Byte);
const
  Speeds: array[0..2] of Word = (Speed100bps or SpeedFullDuplex, Speed1000bps or SpeedFullDuplex,
    Speed2500bps or SpeedFullDuplex);
  SpeedNames: array[0..2] of string = ('100', '1000', '2500');
var
  Replay: TReplay;
  Chip: TR8152;
  Identity: TR8152Identity;
  Value: array[0..3] of Byte;
  Index: Integer;
  Path: string;
begin
  Path := TraceDirectory + Name + '.trace';
  if not FileExists(Path) then
  begin
    Check(False, 'r8152: ' + Path + ' is there');
    Exit;
  end;
  FillChar(Replay, SizeOf(Replay), 0);
  Replay.Name := Name;
  Replay.Lines := TStringList.Create;
  Replay.Lines.LoadFromFile(Path);
  FillChar(Chip, SizeOf(Chip), 0);
  Replay.Chip := @Chip;
  Chip.Host.Context := @Replay;
  Chip.Host.Control := @ReplayControl;
  Chip.Host.SleepMilliseconds := @ReplaySleepMilliseconds;
  Chip.Host.SleepRange := @ReplaySleepRange;
  Chip.Host.Microseconds := @ReplayMicroseconds;
  Chip.Host.QueueReset := @ReplayQueueReset;
  Chip.Host.EnableLpm := @ReplayEnableLpm;
  Chip.Host.StartRx := @ReplayStartRx;
  Chip.Host.StopRx := @ReplayStopRx;
  Chip.Host.StopTx := @ReplayStopTx;
  Chip.Host.Carrier := @ReplayCarrier;
  Chip.Host.ApplyRxMode := @ReplayApplyRxMode;
  Chip.Host.ScheduleLinkChange := @ReplayScheduleLinkChange;
  Chip.Host.ReadPassthruAddress := @ReplayReadPassthruAddress;

  StartPhase(@Replay, 'probe');
  { __rtl_get_hw_ver: its own usb_control_msg. }
  ReplayControl(@Replay, Rtl8152ReqtRead, PlaTcr0, McuTypePla, 4, @Value[0]);
  Chip.Version := RtlVersionOfTcr0(Value[0] or (LongWord(Value[1]) shl 8) or (LongWord(Value[2]) shl 16) or
    (LongWord(Value[3]) shl 24));
  Check(Chip.Version <> RtlVerUnknown, 'r8152 ' + Name + ': the version is known');
  Chip.UsbSpeed := UsbSpeed;
  Chip.Mtu := EthDataLen;
  RtlResetOcpBase(@Chip);
  FillChar(Identity, SizeOf(Identity), 0);
  Identity.VendorId := VendorIdRealtek;
  Identity.RemoteWakeup := True;
  Check(R8152ProbeSettings(@Chip, Identity), 'r8152 ' + Name + ': rtl_ops_init knows it');
  R8152ProbeInit(@Chip);
  Event(@Replay, 'queue phy work');
  SetEthernetAddress(@Chip, False);
  CheckNumber(Chip.Address[0] or (Chip.Address[1] shl 8) or (Chip.Address[5] shl 16), $02E000,
    'r8152 ' + Name + ': the address from PLA_BACKUP');

  StartPhase(@Replay, 'phy');
  RtlHwPhyWork(@Chip);

  StartPhase(@Replay, 'open');
  Rtl8152Open(@Chip);

  for Index := 0 to High(Speeds) do
  begin
    StartPhase(@Replay, 'link ' + SpeedNames[Index]);
    SetFlag(@Chip, FlagLinkChange);
    RtlLinkWork(@Chip);
    Check(Chip.CarrierOk, 'r8152 ' + Name + ': the carrier is on at ' + SpeedNames[Index]);
    StartPhase(@Replay, 'link down');
    SetFlag(@Chip, FlagLinkChange);
    RtlLinkWork(@Chip);
    Check(not Chip.CarrierOk, 'r8152 ' + Name + ': the carrier is off');
  end;

  StartPhase(@Replay, 'close');
  Rtl8152Close(@Chip);
  StartPhase(@Replay, 'end');
  Check(Replay.Requests > 50, 'r8152 ' + Name + ': the scenario made its requests');
  Replay.Lines.Free;
end;

{ --- Framing ------------------------------------------------------------------- }

type
  TReceived = record
    Count: Integer;
    Lengths: array[0..7] of LongWord;
    First: array[0..7] of Byte;
    Checksums: array[0..7] of Boolean;
  end;
  PReceived = ^TReceived;

procedure Collect(Context: Pointer; Frame: PByte; Length: LongWord; ChecksumOk: Boolean);
var
  Received: PReceived;
begin
  Received := PReceived(Context);
  if Received^.Count > High(Received^.Lengths) then
    Exit;
  Received^.Lengths[Received^.Count] := Length;
  Received^.First[Received^.Count] := Frame[0];
  Received^.Checksums[Received^.Count] := ChecksumOk;
  Inc(Received^.Count);
end;

procedure PutDword(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

function GetDword(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure SetUpDescriptors(var Chip: TR8152; Version: Byte);
begin
  FillChar(Chip, SizeOf(Chip), 0);
  Chip.Version := Version;
  Chip.UsbSpeed := UsbSpeedSuperValue;
  RtlOpsInitSettings(@Chip);
  Chip.RxChecksumOffload := True;
end;

procedure TestReceiveV1;
var
  Chip: TR8152;
  Buffer: array[0..511] of Byte;
  Received: TReceived;
  Frames: LongWord;
begin
  SetUpDescriptors(Chip, RtlVer09);
  CheckNumber(Chip.RxDescSize, 24, 'r8152 rx_desc is 24 bytes');
  FillChar(Buffer, SizeOf(Buffer), 0);
  { 60 bytes and the FCS, TCP over IPv4 checked }
  PutDword(@Buffer[0], 64);
  PutDword(@Buffer[4], RdIpv4Cs or RdTcpCs);
  Buffer[24] := $11;
  { next at ALIGN(24 + 64, 8) = 88: 100 bytes and the FCS, IPv4 header bad }
  PutDword(@Buffer[88], 104);
  PutDword(@Buffer[92], RdIpv4Cs or RdUdpCs);
  PutDword(@Buffer[96], Ipf);
  Buffer[112] := $22;
  { next at ALIGN(88 + 24 + 104, 8) = 216: shorter than ETH_ZLEN ends it }
  PutDword(@Buffer[216], 20);
  FillChar(Received, SizeOf(Received), 0);
  Frames := R8152ParseReceive(@Chip, @Buffer[0], 300, @Collect, @Received);
  CheckNumber(Frames, 2, 'r8152 rx: two frames in the aggregate');
  CheckNumber(Received.Lengths[0], 60, 'r8152 rx: the first without its FCS');
  CheckNumber(Received.First[0], $11, 'r8152 rx: the first''s bytes');
  Check(Received.Checksums[0], 'r8152 rx: TCP over IPv4 checked');
  CheckNumber(Received.Lengths[1], 100, 'r8152 rx: the second, at the 8-byte alignment');
  CheckNumber(Received.First[1], $22, 'r8152 rx: the second''s bytes');
  Check(not Received.Checksums[1], 'r8152 rx: IPF set is CHECKSUM_NONE');
  { cut: the second packet runs past the transfer }
  FillChar(Received, SizeOf(Received), 0);
  CheckNumber(R8152ParseReceive(@Chip, @Buffer[0], 200, @Collect, @Received), 1,
    'r8152 rx: a packet past the transfer''s end ends the walk');
  CheckNumber(R8152ParseReceive(@Chip, @Buffer[0], 59, @Collect, @Received), 0,
    'r8152 rx: a transfer under ETH_ZLEN is dropped');
  Chip.RxChecksumOffload := False;
  FillChar(Received, SizeOf(Received), 0);
  R8152ParseReceive(@Chip, @Buffer[0], 300, @Collect, @Received);
  Check(not Received.Checksums[0], 'r8152 rx: without NETIF_F_RXCSUM nothing is checked');
end;

procedure TestReceiveV2;
var
  Chip: TR8152;
  Buffer: array[0..511] of Byte;
  Received: TReceived;
begin
  SetUpDescriptors(Chip, RtlVer16);
  CheckNumber(Chip.RxDescSize, 16, 'r8152 rx_desc_v2 is 16 bytes');
  FillChar(Buffer, SizeOf(Buffer), 0);
  PutDword(@Buffer[0], LongWord(64) shl 17);
  PutDword(@Buffer[8], RdIpv6Cs2 or RdUdpCs2);
  Buffer[16] := $33;
  { next at ALIGN(16 + 64, 16) = 80 }
  PutDword(@Buffer[80], LongWord(70) shl 17);
  PutDword(@Buffer[88], RdIpv4Cs2 or Ipf2);
  Buffer[96] := $44;
  FillChar(Received, SizeOf(Received), 0);
  CheckNumber(R8152ParseReceive(@Chip, @Buffer[0], 166, @Collect, @Received), 2, 'r8152 rx v2: two frames');
  CheckNumber(Received.Lengths[0], 60, 'r8152 rx v2: the length from opts1 bits 31:17');
  Check(Received.Checksums[0], 'r8152 rx v2: UDP over IPv6 checked');
  CheckNumber(Received.First[1], $44, 'r8152 rx v2: the second at the 16-byte alignment');
  Check(not Received.Checksums[1], 'r8152 rx v2: RD_IPV4_CS_2 with IPF_2 is CHECKSUM_NONE');
end;

procedure TestTransmit;
var
  Chip: TR8152;
  Frames: array[0..2] of TNcmFrame;
  Data: array[0..2] of array[0..1599] of Byte;
  Buffer: array of Byte;
  Taken: Integer;
  Length: LongWord;
  Index: Integer;
begin
  SetLength(Buffer, AggBufferBytes + 64);
  for Index := 0 to 2 do
  begin
    FillChar(Data[Index], SizeOf(Data[Index]), $A0 + Index);
    Frames[Index].Data := @Data[Index][0];
  end;
  Frames[0].Length := 60;
  Frames[1].Length := 99;
  Frames[2].Length := 1514;
  SetUpDescriptors(Chip, RtlVer09);
  Length := R8152FillTransmit(@Chip, Frames, 3, @Buffer[0], AggBufferBytes, Taken);
  CheckNumber(Taken, 3, 'r8152 tx: three frames in one aggregate');
  CheckNumber(GetDword(@Buffer[0]), 60 or TxFs or TxLs, 'r8152 tx: opts1 the length, TX_FS and TX_LS');
  CheckNumber(GetDword(@Buffer[4]), 0, 'r8152 tx: opts2 0 (no offload)');
  CheckNumber(Buffer[8], $A0, 'r8152 tx: the frame after the descriptor');
  { second at ALIGN(8 + 60, 4) = 68 }
  CheckNumber(GetDword(@Buffer[68]), 99 or TxFs or TxLs, 'r8152 tx: the second at the 4-byte alignment');
  { third at ALIGN(68 + 8 + 99, 4) = 176 }
  CheckNumber(GetDword(@Buffer[176]), 1514 or TxFs or TxLs, 'r8152 tx: the third');
  CheckNumber(Length, 176 + 8 + 1514, 'r8152 tx: the transfer ends after the last frame');
  { The aggregate's limit: a frame that does not fit waits. }
  Length := R8152FillTransmit(@Chip, Frames, 3, @Buffer[0], 300, Taken);
  CheckNumber(Taken, 2, 'r8152 tx: a frame past the aggregate''s room waits');
  Chip.DellTbRxAggregationBug := True;
  R8152FillTransmit(@Chip, Frames, 3, @Buffer[0], AggBufferBytes, Taken);
  CheckNumber(Taken, 1, 'r8152 tx: the Dell TB16 dock gets one frame a transfer');
  SetUpDescriptors(Chip, RtlVer17);
  Length := R8152FillTransmit(@Chip, Frames, 2, @Buffer[0], AggBufferBytes, Taken);
  CheckNumber(GetDword(@Buffer[0]), 60 or TxFs or TxLs, 'r8152 tx v2: opts1');
  CheckNumber(GetDword(@Buffer[8]), TxV2SetLength(60), 'r8152 tx v2: opts3 tx_v2_set_len');
  CheckNumber(GetDword(@Buffer[12]), TxSig, 'r8152 tx v2: opts4 TX_SIG');
  { second at ALIGN(16 + 60, 16) = 80 }
  CheckNumber(GetDword(@Buffer[80]), 99 or TxFs or TxLs, 'r8152 tx v2: the second at the 16-byte alignment');
  CheckNumber(Length, 80 + 16 + 99, 'r8152 tx v2: the length');
end;

procedure TestIdentity;
var
  Address: array[0..5] of Byte;
  Text: AnsiString;
  Choices: array[0..1] of TUsbConfigurationChoice;
  Identity: TR8152Identity;
begin
  Text := '_AUXMAC_#A0B1C2D3E4F5#';
  Check(ParsePassthruAddress(@Text[1], 22, Address), 'r8152: the pass-through address parses');
  CheckNumber(Address[0], $A0, 'r8152: its first byte');
  CheckNumber(Address[5], $F5, 'r8152: its last byte');
  Text := '_AUXMAC_#A0B1C2D3E4F5!';
  Check(not ParsePassthruAddress(@Text[1], 22, Address), 'r8152: no closing # is refused');
  Text := '_AUXMAC_#A1B1C2D3E4F5#';
  Check(not ParsePassthruAddress(@Text[1], 22, Address), 'r8152: a multicast address is refused');
  CheckNumber(RtlVersionOfTcr0(LongWord($6010) shl 16), RtlVer09, 'r8152: 6010h is RTL_VER_09 (RTL8153B)');
  CheckNumber(RtlVersionOfTcr0(LongWord($7410) shl 16), RtlVer13, 'r8152: 7410h is RTL_VER_13 (RTL8156B)');
  CheckNumber(RtlVersionOfTcr0(LongWord($2020) shl 16), RtlVer17, 'r8152: 2020h is RTL_VER_17 (RTL8159)');
  CheckNumber(RtlVersionOfTcr0(LongWord($7777) shl 16), RtlVerUnknown, 'r8152: an unknown version');
  CheckNumber(RtlVersionOfTcr0(LongWord($5C30 or $0300) shl 16), RtlVer06, 'r8152: VERSION_MASK drops bits');
  Check(R8152DeviceListed($0BDA, $8153), 'r8152: 0BDA:8153 is listed');
  Check(R8152DeviceListed($20F4, $E02C), 'r8152: the table''s last is listed');
  Check(not R8152DeviceListed($0BDA, $8151), 'r8152: 0BDA:8151 is not');
  CheckNumber(RealtekEthernetDeviceCount, 34, 'r8152: rtl8152_table has 34 devices');
  FillChar(Choices, SizeOf(Choices), 0);
  Choices[0].HasInterface := True;
  Choices[0].InterfaceClass := $02;
  Choices[1].HasInterface := True;
  Choices[1].InterfaceClass := $FF;
  CheckNumber(ChooseUsbConfiguration(0, Choices, 2), 0, 'usb_choose_configuration takes the CDC one');
  CheckNumber(ChooseVendorConfiguration(Choices, 2), 1, 'the cfgselector takes the vendor one');
  Choices[1].InterfaceClass := $0A;
  CheckNumber(ChooseVendorConfiguration(Choices, 2), -1, 'no vendor configuration: -ENODEV');
  FillChar(Identity, SizeOf(Identity), 0);
  Identity.VendorId := $0BDA;
  Identity.ProductId := $8153;
  Identity.ParentVendorId := $17EF;
  Check(Rtl8152SupportsLenovoMacPassthru(Identity), 'r8152: an RTL8153 behind a Lenovo hub passes through');
  Identity.ParentVendorId := $8086;
  Check(not Rtl8152SupportsLenovoMacPassthru(Identity), 'r8152: elsewhere not');
end;

procedure TestR8152;
begin
  RunScenario('8152', UsbSpeedHighValue);
  RunScenario('8153', UsbSpeedSuperValue);
  RunScenario('8153b', UsbSpeedSuperValue);
  RunScenario('8153c', UsbSpeedSuperValue);
  RunScenario('8156', UsbSpeedSuperValue);
  RunScenario('8156b', UsbSpeedSuperValue);
  RunScenario('8157', UsbSpeedSuperValue);
  RunScenario('8159', UsbSpeedSuperValue);
  TestReceiveV1;
  TestReceiveV2;
  TestTransmit;
  TestIdentity;
end;

end.
