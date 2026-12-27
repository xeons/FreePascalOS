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
  Host test of the USB4 connection manager's logic (make usb4-test):

  - CRC-32C against the published check values and control packet frames
    against frames worked out independently (a bitwise CRC-32C written
    from the specification, not this code's table);
  - route strings and their arithmetic;
  - capability list walking on synthetic configuration spaces, including
    a list that points at itself;
  - DROM parsing of a USB4 and a Thunderbolt 3 image (CRC-8 of the UID
    and CRC-32C of the data computed independently), and a damaged one;
  - HopID allocation and path planning across two levels of routers;
  - the host interface's descriptor ring bookkeeping;
  - router enumeration, lane bonding and the PCIe, USB3 and DisplayPort
    tunnel state machines against a simulated domain of three routers
    that answers configuration reads and writes the way the
    specification says (router operations, the USB3 bandwidth
    handshake, the DP connection manager handshake, bonding).

  Prints every failed check and exits with 1 if there was one.
}
program Usb4Test;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Usb4.Checksums,
  Usb4.Routes,
  Usb4.ControlPackets,
  Usb4.Registers,
  Usb4.Access,
  Usb4.Capabilities,
  Usb4.Drom,
  Usb4.Topology,
  Usb4.RouterOperations,
  Usb4.RouterSetup,
  Usb4.Links,
  Usb4.Paths,
  Usb4.Tunnels,
  Usb4.Teardown,
  Usb4.NhiRings;

const
  Usb4DromHex = '50efcdab896745230168f37c8f033f00088102000000000008820100000000000c014672616d65776f726b0011025553' +
    '4234205465737420446f636b000f090004ac32240002014433221101';
  Thunderbolt3DromHex = '1888776655443322118bba60990125008680ef1501020801496e74656c0014025468756e646572626f6c7420436162' +
    '6c6500';

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('USB4 TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  if Actual <> Expected then
  begin
    WriteLn('USB4 TEST: failed: ', What, ': got ', Actual, ' (', IntToHex(Actual, 8), '), expected ', Expected,
      ' (', IntToHex(Expected, 8), ')');
    Inc(Failures);
  end;
end;

function HexToBytes(const Text: string): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Text, Index * 2 + 1, 2));
end;

function BytesToHex(Data: PByte; Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Count - 1 do
    Result := Result + LowerCase(IntToHex(Data[Index], 2));
end;

{ ---------------------------------------------------------------------- }
{ Checksums and control packets }

procedure TestChecksums;
var
  Data: array[0..31] of Byte;
  Index: Integer;
  Text: AnsiString;
begin
  Text := '123456789';
  CheckNumber(Crc32c(PByte(PChar(Text)), 9), $E3069283, 'CRC-32C of "123456789"');
  FillChar(Data, SizeOf(Data), 0);
  CheckNumber(Crc32c(@Data[0], 32), $8A9136AA, 'CRC-32C of 32 zero bytes');
  FillChar(Data, SizeOf(Data), $FF);
  CheckNumber(Crc32c(@Data[0], 32), $62A8AB43, 'CRC-32C of 32 FFh bytes');
  for Index := 0 to 31 do
    Data[Index] := Index;
  CheckNumber(Crc32c(@Data[0], 32), $46DD794E, 'CRC-32C of 0..31');
  CheckNumber(Crc32cUpdate(Crc32cUpdate($FFFFFFFF, @Data[0], 10), @Data[10], 22) xor $FFFFFFFF, $46DD794E,
    'CRC-32C in two parts');
  for Index := 0 to 7 do
    Data[Index] := Index + 1;
  CheckNumber(DromCrc8(@Data[0], 8), $E5, 'DROM CRC-8 of 01..08');
end;

procedure CheckFrame(constref Packet: TUsb4Packet; const Expected, What: string);
var
  Buffer: array[0..Usb4MaximumFrameBytes - 1] of Byte;
  Size: Integer;
  Decoded: TUsb4Packet;
  Index: Integer;
begin
  Size := EncodeFrame(Packet, @Buffer[0], SizeOf(Buffer));
  Check(BytesToHex(@Buffer[0], Size) = Expected, What + ': frame ' + BytesToHex(@Buffer[0], Size) + ' expected ' +
    Expected);
  Check(DecodeFrame(Packet.Kind, @Buffer[0], Size, Decoded) = Usb4Decoded, What + ': decodes');
  CheckNumber(Decoded.DwordCount, Packet.DwordCount, What + ': DWORDs back');
  for Index := 0 to Packet.DwordCount - 1 do
    CheckNumber(Decoded.Dwords[Index], Packet.Dwords[Index], What + ': DWORD back');
  Buffer[5] := Buffer[5] xor $10;
  Check(DecodeFrame(Packet.Kind, @Buffer[0], Size, Decoded) = Usb4ChecksumWrong, What + ': damaged frame refused');
end;

procedure TestControlPackets;
var
  Packet: TUsb4Packet;
  Response: TUsb4Packet;
  Data: LongWord;
  Bytes: TBytes;
  Event: TUsb4HotPlugEvent;
  Notification: TUsb4Notification;
  Address: TUsb4ConfigAddress;
  Buffer: array[0..15] of Byte;
begin
  MakeReadRequest(Packet, 1, 0, Usb4SpaceRouter, 0, 5, 0);
  CheckFrame(Packet, '00000000000000010400a000ec1bf2f9', 'read request');
  Data := $80000000;
  MakeWriteRequest(Packet, $0301, 3, Usb4SpaceAdapter, 4, 1, 1, @Data);
  CheckFrame(Packet, '00000000000003010a18200480000000db7c2edf', 'write request');
  MakeHotPlugAck(Packet, 0, 1, False);
  CheckFrame(Packet, '000000000000000080000107bea880fe', 'hot plug acknowledgement');

  Bytes := HexToBytes('8000000000000001800000039bcf20a2');
  Check(DecodeFrame(Usb4PacketHotPlug, @Bytes[0], Length(Bytes), Packet) = Usb4Decoded, 'hot plug event decodes');
  Check(PacketIsFromRouter(Packet), 'hot plug event is from a router');
  CheckNumber(PacketRoute(Packet), 1, 'hot plug event route');
  Check(ReadHotPlugEvent(Packet, Event), 'hot plug event read');
  CheckNumber(Event.Adapter, 3, 'hot plug event adapter');
  Check(Event.Unplugged, 'hot plug event is an unplug');

  Check(DecodeFrame(Usb4PacketRead, @Bytes[0], 8, Packet) = Usb4FrameTooShort, 'short frame refused');
  Check(DecodeFrame(Usb4PacketRead, @Bytes[0], 14, Packet) = Usb4FrameNotDwords, 'odd sized frame refused');

  Address := DecodeAddress(EncodeAddress($1ABC, 60, 63, 3, 2));
  CheckNumber(Address.Offset, $1ABC, 'address offset');
  CheckNumber(Address.Length, 60, 'address length');
  CheckNumber(Address.Adapter, 63, 'address adapter');
  CheckNumber(Address.Space, 3, 'address space');
  CheckNumber(Address.Sequence, 2, 'address sequence');

  { A response matches its request; another sequence does not; an error
    from an upstream router does. }
  MakeReadRequest(Packet, $0301, 2, Usb4SpaceAdapter, $10, 2, 1);
  Response := Packet;
  Response.Dwords[0] := Response.Dwords[0] or Usb4RouteFromRouterBit;
  Response.DwordCount := 5;
  Check(ResponseMatches(Packet, Response), 'read response matches');
  Response.Dwords[2] := EncodeAddress($10, 2, 2, Usb4SpaceAdapter, 2);
  Check(not ResponseMatches(Packet, Response), 'read response of another sequence does not match');
  FillChar(Response, SizeOf(Response), 0);
  Response.Kind := Usb4PacketNotification;
  Response.DwordCount := 3;
  Response.Dwords[0] := Usb4RouteFromRouterBit;
  Response.Dwords[1] := 1;
  Response.Dwords[2] := Usb4EventAdapterNotConnected or (3 shl 8);
  Check(ResponseMatches(Packet, Response), 'error from an upstream router matches');
  Check(ReadNotification(Response, Notification), 'notification read');
  CheckNumber(Notification.Adapter, 3, 'notification adapter');
  CheckNumber(ExpectedResponseDwords(Packet), 5, 'read response size');
  FillChar(Buffer, SizeOf(Buffer), 0);
end;

{ ---------------------------------------------------------------------- }
{ Routes }

procedure TestRoutes;
var
  Deep: TUsb4Route;
  Level: Integer;
begin
  CheckNumber(DownstreamRoute(0, 1), 1, 'route below the host router');
  CheckNumber(DownstreamRoute(1, 3), $0301, 'route two levels down');
  CheckNumber(RouteDepth($0301), 2, 'depth of 0301h');
  CheckNumber(ParentRoute($0301), 1, 'parent route');
  CheckNumber(ParentRoute(1), 0, 'parent of a first level router');
  CheckNumber(RouteAdapterAt($0301, 0), 1, 'adapter at depth 0');
  CheckNumber(RouteAdapterAt($0301, 1), 3, 'adapter at depth 1');
  Check(RouteIsBelow($0301, 1), '0301h is below 1');
  Check(RouteIsBelow($0301, 0), 'everything is below the host router');
  Check(not RouteIsBelow($0302, $0301), '0302h is not below 0301h');
  Check(not RouteIsBelow(1, $0301), 'a router is not below its child');
  CheckNumber(DownstreamRoute(1, 0), 0, 'adapter 0 has nothing below');
  CheckNumber(DownstreamRoute(1, 64), 0, 'adapter 64 does not exist');
  Deep := 0;
  for Level := 1 to Usb4MaximumDepth do
    Deep := DownstreamRoute(Deep, 1);
  CheckNumber(RouteDepth(Deep), Usb4MaximumDepth, 'six levels deep');
  CheckNumber(DownstreamRoute(Deep, 1), 0, 'no seventh level');
  Check(RouteIsValid(Deep), 'deepest route valid');
  Check(not RouteIsValid($0001000000000000 or 1), 'route with a gap invalid');
end;

{ ---------------------------------------------------------------------- }
{ The simulated domain }

const
  SimRouters = 4;
  SimAdapters = 16;
  SimLaneCapability = $13;
  SimPortCapability = $20;
  SimProtocolCapability = $10;

type
  TSimAdapter = record
    Present: Boolean;
    Space: array[0..255] of LongWord;
    Path: array[0..63] of LongWord;
  end;

  TSimRouter = record
    Present: Boolean;
    Route: TUsb4Route;
    Space: array[0..63] of LongWord;
    Adapters: array[0..SimAdapters - 1] of TSimAdapter;
    Drom: TBytes;
  end;

  TSimWrite = record
    Route: TUsb4Route;
    Adapter: Byte;
    Space: Byte;
    Offset: Word;
    Value: LongWord;
  end;

var
  Sim: array[0..SimRouters - 1] of TSimRouter;
  SimTime: QWord;
  SimLog: array[0..4095] of TSimWrite;
  SimLogCount: Integer;
  SimReads: Integer;

function SimFind(Route: TUsb4Route): Integer;
var
  Index: Integer;
begin
  for Index := 0 to SimRouters - 1 do
    if Sim[Index].Present and (Sim[Index].Route = Route) then
      Exit(Index);
  Result := -1;
end;

procedure SimRouterOperation(var Router: TSimRouter);
var
  Opcode: LongWord;
  Metadata: LongWord;
  Address: Integer;
  Dwords: Integer;
  Index: Integer;
  Value: LongWord;
  Position: Integer;
begin
  Opcode := Router.Space[RouterCs26] and $FFFF;
  Metadata := Router.Space[RouterCs25];
  Value := 0;
  case Opcode of
    RouterOperationDromRead:
      if Length(Router.Drom) = 0 then
        Value := RouterCs26NotSupported
      else
      begin
        Address := Metadata and DromReadAddressMask;
        Dwords := (Metadata and DromReadSizeMask) shr DromReadSizeShift;
        for Index := 0 to Dwords * 4 - 1 do
        begin
          Position := Address + Index;
          if Index mod 4 = 0 then
            Router.Space[RouterCs9 + Index div 4] := 0;
          if Position < Length(Router.Drom) then
            Router.Space[RouterCs9 + Index div 4] := Router.Space[RouterCs9 + Index div 4] or
              (LongWord(Router.Drom[Position]) shl ((Index mod 4) * 8));
        end;
      end;
  else
    Value := RouterCs26NotSupported;
  end;
  Router.Space[RouterCs26] := Opcode or Value;
end;

procedure SimSetWidth(var Adapter: TSimAdapter; Width: LongWord);
var
  Offset: Integer;
begin
  Offset := SimLaneCapability + LaneCs1;
  Adapter.Space[Offset] := (Adapter.Space[Offset] and not (LongWord($3F) shl LaneCs1CurrentWidthShift)) or
    (Width shl LaneCs1CurrentWidthShift);
end;

procedure SimAdapterWritten(RouterIndex: Integer; AdapterNumber: Integer; Offset: Integer);
var
  Adapter: ^TSimAdapter;
  Below: Integer;
  Value: LongWord;
begin
  Adapter := @Sim[RouterIndex].Adapters[AdapterNumber];
  Value := Adapter^.Space[Offset];
  { USB3 connection manager request: the host controller acknowledges at
    once. }
  if ((Adapter^.Space[AdapterCs2] and AdapterCs2TypeMask) = AdapterTypeUsb3Down) and
     (Offset = SimProtocolCapability + Usb3Cs2) then
  begin
    if (Value and Usb3Cs2ConnectionManagerRequest) <> 0 then
      Adapter^.Space[SimProtocolCapability + Usb3Cs1] := Adapter^.Space[SimProtocolCapability + Usb3Cs1] or
        Usb3Cs1HostControllerAck
    else
      Adapter^.Space[SimProtocolCapability + Usb3Cs1] := Adapter^.Space[SimProtocolCapability + Usb3Cs1] and
        not Usb3Cs1HostControllerAck;
  end;
  { DP connection manager handshake: done at once. }
  if ((Adapter^.Space[AdapterCs2] and AdapterCs2TypeMask) = AdapterTypeDpOut) and
     (Offset = SimProtocolCapability + DpStatus) then
    Adapter^.Space[Offset] := Value and not DpStatusControlConnectionManagerHandshake;
  { Lane bonding: the link becomes dual at both ends. }
  if ((Adapter^.Space[AdapterCs2] and AdapterCs2TypeMask) = AdapterTypeLane) and
     (Offset = SimLaneCapability + LaneCs1) and ((Value and LaneCs1Bonding) <> 0) then
  begin
    SimSetWidth(Adapter^, LaneWidthDual);
    SimSetWidth(Sim[RouterIndex].Adapters[AdapterNumber + 1], LaneWidthDual);
    Below := SimFind(DownstreamRoute(Sim[RouterIndex].Route, AdapterNumber));
    if Below >= 0 then
    begin
      SimSetWidth(Sim[Below].Adapters[1], LaneWidthDual);
      SimSetWidth(Sim[Below].Adapters[2], LaneWidthDual);
    end;
  end;
end;

function SimRead(Context: Pointer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word; Count: Integer;
  Data: PLongWord): TUsb4Result;
var
  Index: Integer;
  RouterIndex: Integer;
begin
  Inc(SimReads);
  RouterIndex := SimFind(Route);
  if RouterIndex < 0 then
    Exit(Usb4TimedOut);
  for Index := 0 to Count - 1 do
    case Space of
      Usb4SpaceRouter:
        if Offset + Index <= High(Sim[RouterIndex].Space) then
          Data[Index] := Sim[RouterIndex].Space[Offset + Index]
        else
          Exit(Usb4RouterError);
      Usb4SpaceAdapter, Usb4SpacePath:
        begin
          if (Adapter >= SimAdapters) or not Sim[RouterIndex].Adapters[Adapter].Present then
            Exit(Usb4RouterError);
          if Space = Usb4SpaceAdapter then
          begin
            if Offset + Index > 255 then
              Exit(Usb4RouterError);
            Data[Index] := Sim[RouterIndex].Adapters[Adapter].Space[Offset + Index];
          end
          else
          begin
            if Offset + Index > 63 then
              Exit(Usb4RouterError);
            Data[Index] := Sim[RouterIndex].Adapters[Adapter].Path[Offset + Index];
          end;
        end;
    else
      Exit(Usb4RouterError);
    end;
  Result := Usb4Success;
end;

function SimWrite(Context: Pointer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word; Count: Integer;
  Data: PLongWord): TUsb4Result;
var
  Index: Integer;
  RouterIndex: Integer;
  Position: Integer;
begin
  RouterIndex := SimFind(Route);
  if RouterIndex < 0 then
    Exit(Usb4TimedOut);
  for Index := 0 to Count - 1 do
  begin
    Position := Offset + Index;
    if SimLogCount <= High(SimLog) then
    begin
      SimLog[SimLogCount].Route := Route;
      SimLog[SimLogCount].Adapter := Adapter;
      SimLog[SimLogCount].Space := Space;
      SimLog[SimLogCount].Offset := Position;
      SimLog[SimLogCount].Value := Data[Index];
      Inc(SimLogCount);
    end;
    case Space of
      Usb4SpaceRouter:
        begin
          if Position > High(Sim[RouterIndex].Space) then
            Exit(Usb4RouterError);
          Sim[RouterIndex].Space[Position] := Data[Index];
          if (Position = RouterCs26) and ((Data[Index] and RouterCs26Valid) <> 0) then
            SimRouterOperation(Sim[RouterIndex]);
          if (Position = RouterCs5) and ((Data[Index] and RouterCs5ConfigurationValid) <> 0) then
            Sim[RouterIndex].Space[RouterCs6] := Sim[RouterIndex].Space[RouterCs6] or RouterCs6ConfigurationReady;
        end;
      Usb4SpaceAdapter:
        begin
          if (Adapter >= SimAdapters) or not Sim[RouterIndex].Adapters[Adapter].Present or (Position > 255) then
            Exit(Usb4RouterError);
          Sim[RouterIndex].Adapters[Adapter].Space[Position] := Data[Index];
          SimAdapterWritten(RouterIndex, Adapter, Position);
        end;
      Usb4SpacePath:
        begin
          if (Adapter >= SimAdapters) or not Sim[RouterIndex].Adapters[Adapter].Present or (Position > 63) then
            Exit(Usb4RouterError);
          { The router finishes at once: never pending. }
          if Position mod 2 = 1 then
            Sim[RouterIndex].Adapters[Adapter].Path[Position] := Data[Index] and not LongWord(1 shl 28)
          else
            Sim[RouterIndex].Adapters[Adapter].Path[Position] := Data[Index];
        end;
    else
      Exit(Usb4RouterError);
    end;
  end;
  Result := Usb4Success;
end;

procedure SimDelay(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(SimTime, Milliseconds);
end;

function SimClock(Context: Pointer): QWord;
begin
  { Every look at the clock takes a little time, so polls end. }
  Inc(SimTime);
  Result := SimTime;
end;

function MakeAccess: TUsb4Access;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Read := @SimRead;
  Result.Write := @SimWrite;
  Result.Delay := @SimDelay;
  Result.Clock := @SimClock;
end;

procedure SimAddAdapter(var Router: TSimRouter; Number: Integer; AdapterType: LongWord; Lane0: Boolean);
var
  Adapter: ^TSimAdapter;
begin
  Adapter := @Router.Adapters[Number];
  Adapter^.Present := True;
  Adapter^.Space[AdapterCs2] := AdapterType;
  Adapter^.Space[AdapterCs3] := LongWord(Number) shl AdapterCs3NumberShift;
  Adapter^.Space[AdapterCs4] := LongWord(120) shl AdapterCs4TotalBuffersShift;
  Adapter^.Space[AdapterCs5] := 15 or (LongWord(15) shl AdapterCs5MaxOutputHopShift);
  if AdapterType = AdapterTypeLane then
  begin
    Adapter^.Space[AdapterCs1] := SimLaneCapability;
    Adapter^.Space[SimLaneCapability] := AdapterCapabilityLane shl 8;
    Adapter^.Space[SimLaneCapability + LaneCs0] := (AdapterCapabilityLane shl 8) or (LongWord(3) shl 20);
    Adapter^.Space[SimLaneCapability + LaneCs1] := (LongWord(LaneStateCl0) shl LaneCs1StateShift) or
      (LongWord(LaneSpeedGen3) shl LaneCs1CurrentSpeedShift) or (LongWord(LaneWidthSingle) shl LaneCs1CurrentWidthShift);
    { Control path credits. }
    Adapter^.Path[0] := LongWord(2) shl 17;
    if Lane0 then
    begin
      Adapter^.Space[SimLaneCapability + LaneCs0] := Adapter^.Space[SimLaneCapability + LaneCs0] or SimPortCapability;
      Adapter^.Space[SimPortCapability] := AdapterCapabilityUsb4Port shl 8;
      Adapter^.Space[SimPortCapability + PortCs18] := PortCs18BondingEnabled;
    end;
  end
  else if AdapterType <> AdapterTypeHostInterface then
  begin
    Adapter^.Space[AdapterCs1] := SimProtocolCapability;
    Adapter^.Space[SimProtocolCapability] := AdapterCapabilityAdapter shl 8;
  end;
end;

procedure SimAddRouter(Index: Integer; Route: TUsb4Route; DeviceId: Word; MaxAdapter: Integer);
begin
  FillChar(Sim[Index], SizeOf(TSimRouter), 0);
  Sim[Index].Present := True;
  Sim[Index].Route := Route;
  Sim[Index].Space[RouterCs0] := $8087 or (LongWord(DeviceId) shl 16);
  Sim[Index].Space[RouterCs1] := $28 or (LongWord(MaxAdapter) shl RouterCs1MaxAdapterShift) or
    (LongWord(1) shl RouterCs1RevisionShift);
  Sim[Index].Space[RouterCs4] := LongWord($20) shl RouterCs4Usb4VersionShift;
  Sim[Index].Space[RouterCs6] := RouterCs6RouterReady;
  Sim[Index].Space[RouterCs7] := $11223344;
  Sim[Index].Space[RouterCs7 + 1] := LongWord(Index);
  { A TMU capability, then a short vendor specific one (link controller). }
  Sim[Index].Space[$28] := $30 or (RouterCapabilityTmu shl 8);
  Sim[Index].Space[$30] := (RouterCapabilityVendorSpecific shl 8) or (LongWord(VendorCapabilityLinkController) shl 16) or
    (LongWord(4) shl 24);
end;

{ Host router (route 0): lanes 1-2 and 3-4, host interface 5, DP IN 6,
  PCIe down 7, USB3 down 8. Router 1 (route 1, below host adapter 1):
  lanes 1-2 up, 3-4 down, PCIe up 5, USB3 up 6, DP OUT 7, PCIe down 8.
  Router 2 (route 0301h, below router 1's adapter 3): lanes 1-2 up,
  PCIe up 3. }
procedure BuildSimulatedDomain;
begin
  FillChar(SimLog, SizeOf(SimLog), 0);
  SimLogCount := 0;
  SimTime := 0;
  SimAddRouter(0, 0, $463E, 8);
  SimAddAdapter(Sim[0], 1, AdapterTypeLane, True);
  SimAddAdapter(Sim[0], 2, AdapterTypeLane, False);
  SimAddAdapter(Sim[0], 3, AdapterTypeLane, True);
  SimAddAdapter(Sim[0], 4, AdapterTypeLane, False);
  SimAddAdapter(Sim[0], 5, AdapterTypeHostInterface, False);
  SimAddAdapter(Sim[0], 6, AdapterTypeDpIn, False);
  SimAddAdapter(Sim[0], 7, AdapterTypePcieDown, False);
  SimAddAdapter(Sim[0], 8, AdapterTypeUsb3Down, False);
  { DP IN: HBR3 x4. }
  Sim[0].Adapters[6].Space[SimProtocolCapability + DpLocalCapability] := (LongWord(DpRateHbr3) shl DpCapabilityRateShift) or
    (LongWord(DpLanes4) shl DpCapabilityLanesShift);
  Sim[0].Adapters[8].Space[SimProtocolCapability + Usb3Cs4] := LongWord(Usb3LinkRate20G) shl Usb3Cs4MaximumLinkRateShift;

  SimAddRouter(1, 1, $1234, 9);
  SimAddAdapter(Sim[1], 1, AdapterTypeLane, True);
  SimAddAdapter(Sim[1], 2, AdapterTypeLane, False);
  SimAddAdapter(Sim[1], 3, AdapterTypeLane, True);
  SimAddAdapter(Sim[1], 4, AdapterTypeLane, False);
  SimAddAdapter(Sim[1], 5, AdapterTypePcieUp, False);
  SimAddAdapter(Sim[1], 6, AdapterTypeUsb3Up, False);
  SimAddAdapter(Sim[1], 7, AdapterTypeDpOut, False);
  SimAddAdapter(Sim[1], 8, AdapterTypePcieDown, False);
  { DP OUT: HBR2 x4. }
  Sim[1].Adapters[7].Space[SimProtocolCapability + DpLocalCapability] := (LongWord(DpRateHbr2) shl DpCapabilityRateShift) or
    (LongWord(DpLanes4) shl DpCapabilityLanesShift);
  Sim[1].Adapters[6].Space[SimProtocolCapability + Usb3Cs4] := LongWord(Usb3LinkRate20G) shl Usb3Cs4MaximumLinkRateShift;
  Sim[1].Drom := HexToBytes(Usb4DromHex);

  SimAddRouter(2, $0301, $5678, 3);
  SimAddAdapter(Sim[2], 1, AdapterTypeLane, True);
  SimAddAdapter(Sim[2], 2, AdapterTypeLane, False);
  SimAddAdapter(Sim[2], 3, AdapterTypePcieUp, False);
  Sim[3].Present := False;
end;

{ Finds the first logged write matching, from index From; -1 if none. }
function FindWrite(From: Integer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word; Mask, Wanted: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := From to SimLogCount - 1 do
    if (SimLog[Index].Route = Route) and (SimLog[Index].Adapter = Adapter) and (SimLog[Index].Space = Space) and
       (SimLog[Index].Offset = Offset) and ((SimLog[Index].Value and Mask) = Wanted) then
      Exit(Index);
  Result := -1;
end;

{ ---------------------------------------------------------------------- }
{ Capability lists }

procedure TestCapabilities;
var
  Access: TUsb4Access;
  Offset: Word;
begin
  BuildSimulatedDomain;
  Access := MakeAccess;
  Check(FindRouterCapability(Access, 0, RouterCapabilityTmu, -1, Offset) = Usb4Success, 'router capability walk');
  CheckNumber(Offset, $28, 'TMU capability offset');
  Check(FindRouterCapability(Access, 0, RouterCapabilityVendorSpecific, VendorCapabilityLinkController, Offset) =
    Usb4Success, 'vendor specific capability walk');
  CheckNumber(Offset, $30, 'link controller capability offset');
  FindRouterCapability(Access, 0, RouterCapabilityVendorSpecific, 9, Offset);
  CheckNumber(Offset, 0, 'absent vendor specific capability');
  FindAdapterCapability(Access, 0, 1, AdapterCapabilityUsb4Port, Offset);
  CheckNumber(Offset, SimPortCapability, 'USB4 port capability of lane 0');
  FindAdapterCapability(Access, 0, 2, AdapterCapabilityUsb4Port, Offset);
  CheckNumber(Offset, 0, 'lane 1 has no USB4 port capability');
  FindAdapterCapability(Access, 0, 7, AdapterCapabilityAdapter, Offset);
  CheckNumber(Offset, SimProtocolCapability, 'PCIe adapter capability');

  { A long vendor specific capability that points at itself. }
  Sim[2].Space[RouterCs1] := (Sim[2].Space[RouterCs1] and not LongWord($FF)) or $20;
  Sim[2].Space[$20] := RouterCapabilityVendorSpecific shl 8 or (LongWord(1) shl 16);
  Sim[2].Space[$21] := $20;
  SimReads := 0;
  Check(FindRouterCapability(Access, $0301, RouterCapabilityTmu, -1, Offset) = Usb4Success,
    'walk of a looping list ends');
  CheckNumber(Offset, 0, 'nothing found in a looping list');
  Check(SimReads < 10, 'looping list read only a few times');
  { An adapter list that points at itself. }
  Sim[2].Adapters[3].Space[SimProtocolCapability] := SimProtocolCapability or ($09 shl 8);
  FindAdapterCapability(Access, $0301, 3, AdapterCapabilityAdapter, Offset);
  CheckNumber(Offset, 0, 'looping adapter list ends');
end;

{ ---------------------------------------------------------------------- }
{ DROM }

procedure TestDrom;
var
  Image: TBytes;
  Information: TDromInformation;
begin
  Image := HexToBytes(Usb4DromHex);
  CheckNumber(DromSizeFromHeader(@Image[0], 16), Length(Image), 'USB4 DROM size from its header');
  Check(ParseDrom(@Image[0], Length(Image), Information) = DromParsed, 'USB4 DROM parsed');
  Check(Information.UidChecksumGood, 'USB4 DROM UID CRC-8');
  Check(Information.DataChecksumGood, 'USB4 DROM data CRC-32C');
  CheckNumber(Information.Revision, 3, 'USB4 DROM revision');
  CheckNumber(Int64(Information.Uid), Int64($0123456789ABCDEF), 'USB4 DROM UID');
  Check(StrPas(Information.VendorName) = 'Framework', 'USB4 DROM vendor name: ' + StrPas(Information.VendorName));
  Check(StrPas(Information.DeviceName) = 'USB4 Test Dock', 'USB4 DROM device name: ' + StrPas(Information.DeviceName));
  CheckNumber(Information.VendorId, $32AC, 'USB4 DROM product descriptor vendor');
  CheckNumber(Information.ProductId, $0024, 'USB4 DROM product descriptor product');
  CheckNumber(Information.EntryCount, 5, 'USB4 DROM entries');

  Image := HexToBytes(Thunderbolt3DromHex);
  Check(ParseDrom(@Image[0], Length(Image), Information) = DromParsed, 'Thunderbolt 3 DROM parsed');
  Check(Information.UidChecksumGood and Information.DataChecksumGood, 'Thunderbolt 3 DROM checksums');
  CheckNumber(Information.VendorId, $8086, 'Thunderbolt 3 DROM vendor');
  CheckNumber(Information.ProductId, $15EF, 'Thunderbolt 3 DROM model');
  Check(StrPas(Information.DeviceName) = 'Thunderbolt Cable', 'Thunderbolt 3 DROM device name');

  { Damage: a changed data byte, then an entry running past the end,
    then a truncated image. }
  Image := HexToBytes(Usb4DromHex);
  Image[40] := Image[40] xor 1;
  ParseDrom(@Image[0], Length(Image), Information);
  Check(not Information.DataChecksumGood, 'damaged DROM data CRC noticed');
  Image := HexToBytes(Usb4DromHex);
  Image[16] := 200;
  Check(ParseDrom(@Image[0], Length(Image), Information) = DromEntryOverrun, 'entry past the end refused');
  Image := HexToBytes(Usb4DromHex);
  Check(ParseDrom(@Image[0], 40, Information) = DromSizeMismatch, 'truncated DROM refused');
  Check(ParseDrom(@Image[0], 4, Information) = DromTooShort, 'tiny DROM refused');
end;

{ ---------------------------------------------------------------------- }
{ The descriptor rings }

procedure TestRings;
var
  Descriptors: array[0..3] of TNhiDescriptor;
  State: TNhiRingState;
  Completion: TNhiCompletion;
  Index: Integer;
begin
  FillChar(Descriptors, SizeOf(Descriptors), 0);
  InitializeRingState(State, 4, True);
  Check(RingIsEmpty(State), 'new ring empty');
  CheckNumber(PostDescriptor(State, @Descriptors[0], $1000, 20, Usb4PacketRead, Usb4PacketRead), 0, 'first post');
  CheckNumber(Descriptors[0].Control and $FFFFF, 20 or (1 shl 12) or (1 shl 16), 'length, eof and sof');
  Check((Descriptors[0].Control and NhiDescriptorInterrupt) <> 0, 'interrupt requested');
  CheckNumber(PostDescriptor(State, @Descriptors[0], $2000, 16, 2, 2), 1, 'second post');
  CheckNumber(PostDescriptor(State, @Descriptors[0], $3000, 16, 2, 2), 2, 'third post');
  Check(RingIsFull(State), 'ring of 4 full with 3 posted');
  CheckNumber(PostDescriptor(State, @Descriptors[0], $4000, 16, 2, 2), -1, 'no post into a full ring');
  CheckNumber(RingDoorbellValue(State), 3 shl 16, 'transmit doorbell carries the producer in 31:16');
  Check(not TakeCompletedDescriptor(State, @Descriptors[0], Completion), 'nothing done yet');
  CompleteDescriptor(@Descriptors[0], -1, 0, 0, 0);
  Check(TakeCompletedDescriptor(State, @Descriptors[0], Completion), 'first done');
  CheckNumber(Completion.Index, 0, 'first done index');
  Check(not TakeCompletedDescriptor(State, @Descriptors[0], Completion), 'second not done yet');
  CheckNumber(PostDescriptor(State, @Descriptors[0], $4000, 16, 2, 2), 3, 'post after one done');
  CheckNumber(PostDescriptor(State, @Descriptors[0], $5000, 16, 2, 2), -1, 'full again');

  FillChar(Descriptors, SizeOf(Descriptors), 0);
  InitializeRingState(State, 4, False);
  for Index := 0 to 2 do
    PostDescriptor(State, @Descriptors[0], $1000 * (Index + 1), 0, 0, 0);
  CheckNumber(RingDoorbellValue(State), 3, 'receive doorbell carries the producer in 15:0');
  CheckNumber(Descriptors[1].Control and $FFFFF, 0, 'receive descriptor leaves length to the controller');
  CompleteDescriptor(@Descriptors[0], 24, Usb4PacketHotPlug, Usb4PacketHotPlug, 0);
  Check(TakeCompletedDescriptor(State, @Descriptors[0], Completion), 'received frame');
  CheckNumber(Completion.Length, 24, 'received length');
  CheckNumber(Completion.Sof, Usb4PacketHotPlug, 'received start of frame');
  CompleteDescriptor(@Descriptors[1], 12, 3, 3, NhiDescriptorCrcError);
  Check(TakeCompletedDescriptor(State, @Descriptors[0], Completion), 'damaged frame taken');
  Check((Completion.Flags and NhiDescriptorCrcError) <> 0, 'CRC error flag seen');
end;

{ ---------------------------------------------------------------------- }
{ Topology, router setup and links }

var
  Topology: TUsb4Topology;

procedure SetUpRouter(Index: Integer; Route: TUsb4Route; Parent: Integer; Upstream: Byte; Access: TUsb4Access);
var
  Slot: Integer;
begin
  Slot := AddRouter(Topology, Route, Parent);
  CheckNumber(Slot, Index, 'router slot');
  Topology.Routers[Slot].UpstreamAdapter := Upstream;
  Check(ReadRouterIdentity(Access, Topology.Routers[Slot]) = Usb4Success, 'router identity read');
  Check(ReadRouterAdapters(Access, Topology.Routers[Slot]) = Usb4Success, 'router adapters read');
  Check(EnumerateRouter(Access, Topology.Routers[Slot]) = Usb4Success, 'router enumerated');
  if Parent >= 0 then
  begin
    LinkRouters(Topology, Parent, RouteAdapterAt(Route, Topology.Routers[Parent].Depth), Slot, Upstream);
    Check(SetUpDeviceRouter(Access, Topology.Routers[Slot], Topology.Routers[Parent],
      LinkIsUsb4(Access, Route, Topology.Routers[Slot].Adapters[Upstream])) = Usb4Success, 'device router set up');
  end;
end;

procedure TestRouterSetup;
var
  Access: TUsb4Access;
  Router: PUsb4Router;
  Image: array[0..127] of Byte;
  Information: TDromInformation;
  Size: Integer;
begin
  BuildSimulatedDomain;
  Access := MakeAccess;
  ClearTopology(Topology);
  SetUpRouter(0, 0, -1, 0, Access);
  Router := @Topology.Routers[0];
  CheckNumber(Router^.VendorId, $8087, 'host router vendor');
  CheckNumber(Router^.DeviceId, $463E, 'host router device');
  CheckNumber(Router^.MaxAdapter, 8, 'host router adapters');
  CheckNumber(Router^.Usb4Version, 1, 'host router USB4 version');
  CheckNumber(Router^.TmuCapability, $28, 'host router TMU capability');
  CheckNumber(Router^.Adapters[1].Usb4PortCapability, SimPortCapability, 'host lane 0 port capability');
  CheckNumber(Router^.Adapters[1].OtherLane, 2, 'lane 1 paired with lane 0');
  CheckNumber(Router^.Adapters[3].OtherLane, 4, 'second port paired');
  CheckNumber(Router^.Adapters[7].AdapterCapability, SimProtocolCapability, 'PCIe adapter capability found');
  CheckNumber(Router^.Adapters[7].MaxInputHop, 15, 'max input HopID');
  CheckNumber(Router^.Adapters[1].TotalBuffers, 120, 'lane buffers');
  CheckNumber(Router^.Adapters[1].ControlBuffers, 2, 'control path buffers');
  CheckNumber(FindAdapterOfType(Router^, AdapterTypeDpIn, 1), 6, 'DP IN found');
  { Host router enumeration: route 0, valid, CM version, timeout. }
  Check((Sim[0].Space[RouterCs3] and RouterCs3Valid) <> 0, 'host router valid bit');
  CheckNumber(Sim[0].Space[RouterCs4] and $FFFF, $10FF, 'notification timeout and CM version');

  SetUpRouter(1, 1, 0, 1, Access);
  CheckNumber(Sim[1].Space[RouterCs1] and ($3F shl 8), 1 shl 8, 'router 1 upstream adapter written');
  CheckNumber((Sim[1].Space[RouterCs1] shr RouterCs1DepthShift) and 7, 1, 'router 1 depth written');
  CheckNumber(Sim[1].Space[RouterCs2], 1, 'router 1 route written');
  Check((Sim[1].Space[RouterCs5] and RouterCs5Usb3TunnelingOn) <> 0, 'router 1 USB3 tunneling on');
  Check((Sim[1].Space[RouterCs5] and RouterCs5PcieTunnelingOn) <> 0, 'router 1 PCIe tunneling on');
  CheckNumber(Topology.Routers[0].Adapters[1].RemoteRouter, 1, 'host lane 0 leads to router 1');
  CheckNumber(Topology.Routers[0].Adapters[2].RemoteAdapter, 2, 'host lane 1 leads to router 1 lane 1');
  CheckNumber(RouterBelow(Topology, 0, 1), 1, 'router below host adapter 1');

  { Bonding and the link's attributes. }
  Check(BondLanes(Access, Topology, 1) = Usb4Success, 'lanes bonded');
  Check(Topology.Routers[0].Adapters[1].Bonded and Topology.Routers[1].Adapters[1].Bonded, 'bonded flags');
  Check(FindWrite(0, 0, 1, Usb4SpaceAdapter, SimLaneCapability + LaneCs1, LaneCs1Bonding, LaneCs1Bonding) >= 0,
    'bonding bit set on the downstream lane 0');
  Check(FindWrite(0, 1, 1, Usb4SpaceAdapter, SimLaneCapability + LaneCs1, LaneCs1Bonding, LaneCs1Bonding) < 0,
    'no bonding bit on the upstream lane 0');
  CheckNumber((Sim[1].Adapters[2].Space[SimLaneCapability + LaneCs1] and LaneCs1TargetWidthMask) shr
    LaneCs1TargetWidthShift, LaneCs1TargetWidthDual, 'lane 1 target width dual');
  Check(ReadLinkAttributes(Access, Topology, 1) = Usb4Success, 'link attributes read');
  CheckNumber(Topology.Routers[1].LinkGeneration, 3, 'link generation');
  CheckNumber(Topology.Routers[1].LinkLanes, 2, 'link lanes');
  CheckNumber(LinkBandwidthMegabits(Topology.Routers[1]), 36000, 'link bandwidth less the guard band');
  Check(SetLinkConfigured(Access, Topology, 1, True) = Usb4Success, 'link marked configured');
  Check((Sim[0].Adapters[1].Space[SimPortCapability + PortCs19] and PortCs19PortConfigured) <> 0,
    'downstream port configured');
  Check(SetConfigurationValid(Access, Topology.Routers[1]) = Usb4Success, 'configuration valid');

  { The DROM through the router operation. }
  FillChar(Image, SizeOf(Image), 0);
  Check(ReadDromBytes(Access, 1, 0, @Image[0], 16) = Usb4Success, 'DROM header read');
  Size := DromSizeFromHeader(@Image[0], 16);
  CheckNumber(Size, 76, 'DROM size');
  Check(ReadDromBytes(Access, 1, 0, @Image[0], Size) = Usb4Success, 'DROM read');
  Check(ParseDrom(@Image[0], Size, Information) = DromParsed, 'DROM read parsed');
  Check(Information.DataChecksumGood, 'DROM read checksum');
  Check(StrPas(Information.DeviceName) = 'USB4 Test Dock', 'DROM read device name');
  Check(ReadDromBytes(Access, 0, 0, @Image[0], 16) = Usb4NotSupported, 'host router without DROM operation');
  Check(ReadBufferAllocation(Access, Topology.Routers[1]) = Usb4NotSupported, 'no buffer allocation parameters');
  Check(QueryDpResource(Access, 0, 6), 'DP IN available without the operation');

  SetUpRouter(2, $0301, 1, 1, Access);
  CheckNumber(Topology.Routers[2].Depth, 2, 'router 2 depth');
  CheckNumber(Topology.Routers[1].Adapters[3].RemoteRouter, 2, 'router 1 adapter 3 leads to router 2');
end;

{ ---------------------------------------------------------------------- }
{ HopIDs and paths }

procedure TestPaths;
var
  Path: TUsb4Path;
  Other: TUsb4Path;
  Deep: TUsb4Path;
  A: TUsb4Adapter;
  B: TUsb4Adapter;
begin
  FillChar(A, SizeOf(A), 0);
  FillChar(B, SizeOf(B), 0);
  A.MaxOutputHop := 11;
  B.MaxInputHop := 12;
  CheckNumber(TakeLinkHop(A, B), 8, 'first link HopID');
  CheckNumber(TakeLinkHop(A, B), 9, 'second link HopID');
  Check(TakeHop(B.InputHops, 10), 'input HopID 10 taken elsewhere');
  CheckNumber(TakeLinkHop(A, B), 11, 'HopID taken on the far end skipped');
  CheckNumber(TakeLinkHop(A, B), 0, 'output HopIDs used up');
  GiveBackHop(A.OutputHops, 9);
  GiveBackHop(B.InputHops, 9);
  CheckNumber(TakeLinkHop(A, B), 9, 'given back HopID reused');
  Check(not TakeInputHop(A, 20), 'HopID above the maximum refused');

  { Topology from TestRouterSetup: host - router 1 - router 2. }
  Check(PlanPath(Topology, PathPcie, 0, 7, 8, 1, 5, 8, Path) = Usb4Success, 'PCIe path planned');
  CheckNumber(Path.HopCount, 2, 'PCIe path hops');
  CheckNumber(Path.Hops[0].InAdapter, 7, 'hop 0 enters at the PCIe downstream adapter');
  CheckNumber(Path.Hops[0].OutAdapter, 1, 'hop 0 leaves at lane 0');
  CheckNumber(Path.Hops[0].NextHop, 8, 'hop 0 link HopID');
  CheckNumber(Path.Hops[1].Router, 1, 'hop 1 in router 1');
  CheckNumber(Path.Hops[1].InAdapter, 1, 'hop 1 enters at lane 0');
  CheckNumber(Path.Hops[1].InHop, 8, 'hop 1 input HopID');
  CheckNumber(Path.Hops[1].OutAdapter, 5, 'hop 1 leaves at the PCIe upstream adapter');
  CheckNumber(Path.Hops[0].InitialCredits, 7, 'protocol adapter credits');
  CheckNumber(Path.Hops[1].InitialCredits, 32, 'bonded lane credits');
  Check(Path.Hops[0].EgressFlowControl and not Path.Hops[1].EgressFlowControl, 'egress flow control but the last');

  Check(PlanPath(Topology, PathUsb3, 0, 8, 8, 1, 6, 8, Other) = Usb4Success, 'USB3 path planned');
  CheckNumber(Other.Hops[0].NextHop, 9, 'second path takes the next link HopID');
  Check(PlanPath(Topology, PathPcie, 0, 7, 8, 1, 5, 8, Deep) = Usb4NoResources, 'same source HopID twice refused');
  CheckNumber(Deep.HopCount, 0, 'refused path holds nothing');

  Check(PlanPath(Topology, PathPcie, 1, 8, 8, 2, 3, 8, Deep) = Usb4Success, 'path one level down');
  CheckNumber(Deep.HopCount, 2, 'path one level down hops');
  CheckNumber(Deep.Hops[0].OutAdapter, 3, 'router 1 to router 2 through adapter 3');
  ReleasePath(Topology, Deep);

  { Upstream from router 2 to the host: three hops. }
  Check(PlanPath(Topology, PathPcie, 2, 3, 8, 0, 7, 8, Deep) = Usb4Success, 'upstream path over two links');
  CheckNumber(Deep.HopCount, 3, 'upstream path hops');
  CheckNumber(Deep.Hops[0].OutAdapter, 1, 'router 2 leaves upstream');
  CheckNumber(Deep.Hops[1].InAdapter, 3, 'router 1 entered at adapter 3');
  CheckNumber(Deep.Hops[1].OutAdapter, 1, 'router 1 leaves upstream');
  CheckNumber(Deep.Hops[2].OutAdapter, 7, 'host router delivers to the PCIe downstream adapter');
  ReleasePath(Topology, Deep);
  ReleasePath(Topology, Path);
  ReleasePath(Topology, Other);
  CheckNumber(Topology.Routers[0].Adapters[1].OutputHops.Count, 0, 'host lane HopIDs all given back');
  CheckNumber(Topology.Routers[1].Adapters[1].InputHops.Count, 0, 'router 1 lane HopIDs all given back');
  CheckNumber(Topology.Routers[0].Adapters[7].InputHops.Count, 0, 'PCIe adapter HopIDs all given back');
end;

{ ---------------------------------------------------------------------- }
{ Tunnels }

function PathEntryEnabled(RouterIndex, Adapter, HopId: Integer): Boolean;
begin
  Result := (Sim[RouterIndex].Adapters[Adapter].Path[HopId * 2] and $80000000) <> 0;
end;

procedure TestTunnels;
var
  Access: TUsb4Access;
  Pcie: TUsb4Tunnel;
  Usb3: TUsb4Tunnel;
  Dp: TUsb4Tunnel;
  Broken: TUsb4Tunnel;
  Mark: Integer;
  SourceEnable: Integer;
  TargetEnable: Integer;
  Down: Integer;
  Up: Integer;
  Entry: TUsb4PathEntry;
  Remote: LongWord;
begin
  Access := MakeAccess;

  { PCIe: host adapter 7 to router 1 adapter 5. }
  Check(PlanTunnel(Topology, TunnelPcie, 0, 7, 1, 5, Pcie) = Usb4Success, 'PCIe tunnel planned');
  CheckNumber(Pcie.PathCount, 2, 'PCIe tunnel paths');
  Mark := SimLogCount;
  Check(ActivateTunnel(Access, Topology, Pcie, 0, 0) = Usb4Success, 'PCIe tunnel activated');
  Check(Pcie.State = TunnelActive, 'PCIe tunnel active');
  Check(PathEntryEnabled(0, 7, 8), 'host PCIe path entry enabled');
  DecodePathEntry(Sim[0].Adapters[7].Path[16], Sim[0].Adapters[7].Path[17], Entry);
  CheckNumber(Entry.OutputAdapter, 1, 'host PCIe path entry output adapter');
  CheckNumber(Entry.NextHop, 8, 'host PCIe path entry next HopID');
  CheckNumber(Entry.Priority, 3, 'PCIe priority');
  Check(PathEntryEnabled(1, 1, 8), 'router 1 lane path entry enabled');
  DecodePathEntry(Sim[1].Adapters[1].Path[16], Sim[1].Adapters[1].Path[17], Entry);
  CheckNumber(Entry.OutputAdapter, 5, 'router 1 path entry delivers to PCIe up');
  CheckNumber(Entry.InitialCredits, 32, 'router 1 lane credits');
  Check(PathEntryEnabled(1, 5, 8) and PathEntryEnabled(0, 1, 8), 'upstream path entries enabled');
  TargetEnable := FindWrite(Mark, 1, 5, Usb4SpaceAdapter, SimProtocolCapability + PcieCs0, PcieCs0PathEnable,
    PcieCs0PathEnable);
  SourceEnable := FindWrite(Mark, 0, 7, Usb4SpaceAdapter, SimProtocolCapability + PcieCs0, PcieCs0PathEnable,
    PcieCs0PathEnable);
  Check((TargetEnable >= 0) and (SourceEnable > TargetEnable), 'PCIe upstream adapter enabled before downstream');
  Check(FindWrite(Mark, 0, 7, Usb4SpacePath, 16, $80000000, $80000000) < TargetEnable,
    'paths before the adapters');

  { USB3: host adapter 8 to router 1 adapter 6, bandwidth allocated. }
  Check(PlanTunnel(Topology, TunnelUsb3, 0, 8, 1, 6, Usb3) = Usb4Success, 'USB3 tunnel planned');
  Check(ActivateTunnel(Access, Topology, Usb3, 30000, 30000) = Usb4Success, 'USB3 tunnel activated');
  CheckNumber(Usb3.AllocatedDown, 18000, 'USB3 bandwidth: 90% of 20 Gb/s');
  Check((Sim[0].Adapters[8].Space[SimProtocolCapability + Usb3Cs2] and $FFF) <> 0, 'USB3 bandwidth written');
  Check((Sim[0].Adapters[8].Space[SimProtocolCapability + Usb3Cs2] and Usb3Cs2ConnectionManagerRequest) = 0,
    'USB3 request cleared after');
  Check((Sim[1].Adapters[6].Space[SimProtocolCapability + Usb3Cs0] and (Usb3Cs0PathEnable or Usb3Cs0Valid)) =
    (Usb3Cs0PathEnable or Usb3Cs0Valid), 'USB3 upstream adapter enabled');
  TunnelBandwidth(Usb3, Down, Up);
  CheckNumber(Down, 18000, 'USB3 tunnel bandwidth');
  Check(TunnelUsesLink(Usb3, Topology, 1), 'USB3 tunnel crosses router 1''s link');
  Check(not TunnelUsesLink(Usb3, Topology, 2), 'USB3 tunnel does not cross router 2''s link');

  { DisplayPort with only 10 Gb/s left: HBR2 x4 reduced to HBR2 x2. }
  Check(PlanTunnel(Topology, TunnelDisplayPort, 0, 6, 1, 7, Dp) = Usb4Success, 'DP tunnel planned');
  CheckNumber(Dp.PathCount, 3, 'DP tunnel paths');
  CheckNumber(Dp.Paths[0].Hops[0].InHop, 9, 'DP video HopID');
  Check(ActivateTunnel(Access, Topology, Dp, 10000, 0) = Usb4Success, 'DP tunnel activated');
  CheckNumber(Dp.DpRate, 5400, 'DP rate');
  CheckNumber(Dp.DpLanes, 2, 'DP lanes reduced');
  CheckNumber(Dp.DpBandwidth, 8640, 'DP bandwidth');
  Remote := Sim[0].Adapters[6].Space[SimProtocolCapability + DpRemoteCapability];
  CheckNumber(DpLaneCount(Remote), 2, 'DP IN told of 2 lanes');
  CheckNumber(DpRateMegabits(Remote), 5400, 'DP IN told of HBR2');
  CheckNumber(DpRateMegabits(Sim[1].Adapters[7].Space[SimProtocolCapability + DpRemoteCapability]), 8100,
    'DP OUT told of the DP IN capabilities');
  Check((Sim[1].Adapters[7].Space[SimProtocolCapability + DpStatus] and DpStatusControlUsb4Flag) <> 0,
    'DP handshake started');
  Check((Sim[0].Adapters[6].Space[SimProtocolCapability + DpCs0] and (DpCs0VideoEnable or DpCs0AuxEnable)) =
    (DpCs0VideoEnable or DpCs0AuxEnable), 'DP IN enabled');
  Check(Dp.State = TunnelWaitingForDisplay, 'DP tunnel waits for the display');
  Check(not PollTunnel(Access, Topology, Dp), 'DP still waiting');
  Sim[0].Adapters[6].Space[SimProtocolCapability + DpCommonCapability] := DpCapabilityDprxDone;
  Check(PollTunnel(Access, Topology, Dp) and (Dp.State = TunnelActive), 'DP active once DPRX is done');
  Check(not ReduceDpBandwidth(1000, Down, Up), 'nothing fits 1 Gb/s');

  { Teardown. }
  DeactivateTunnel(Access, Topology, Pcie);
  Check(Pcie.State = TunnelInactive, 'PCIe tunnel inactive');
  Check(not PathEntryEnabled(0, 7, 8) and not PathEntryEnabled(1, 1, 8), 'PCIe path entries disabled');
  Check((Sim[1].Adapters[5].Space[SimProtocolCapability + PcieCs0] and PcieCs0PathEnable) = 0,
    'PCIe upstream adapter disabled');
  ReleaseTunnel(Topology, Pcie);
  DeactivateTunnel(Access, Topology, Dp);
  Check((Sim[1].Adapters[7].Space[SimProtocolCapability + DpCs0] and DpCs0VideoEnable) = 0, 'DP OUT disabled');
  ReleaseTunnel(Topology, Dp);

  { A PCIe tunnel whose upstream adapter never reaches Detect fails and
    leaves nothing behind. }
  Sim[1].Adapters[5].Space[SimProtocolCapability + PcieCs0] := LongWord(6) shl PcieCs0LtssmShift;
  Check(PlanTunnel(Topology, TunnelPcie, 0, 7, 1, 5, Broken) = Usb4Success, 'second PCIe tunnel planned');
  Check(ActivateTunnel(Access, Topology, Broken, 0, 0) = Usb4TimedOut, 'PCIe tunnel without Detect fails');
  Check(Broken.State = TunnelFailed, 'failed state');
  Check(Pos('Detect', StrPas(Broken.FailedStep)) > 0, 'failure says where: ' + StrPas(Broken.FailedStep));
  Check(not PathEntryEnabled(0, 7, 8), 'failed tunnel left no path');
  ReleaseTunnel(Topology, Broken);
  CheckNumber(Topology.Routers[0].Adapters[7].InputHops.Count, 0, 'failed tunnel HopIDs given back');

  { Unplug: router 1 gone; teardown of the USB3 tunnel must not stop at
    the missing router. }
  Sim[1].Present := False;
  Sim[2].Present := False;
  Topology.Routers[1].State := RouterUnplugged;
  Topology.Routers[2].State := RouterUnplugged;
  DeactivateTunnel(Access, Topology, Usb3);
  Check(Usb3.State = TunnelInactive, 'USB3 tunnel down after unplug');
  Check(not PathEntryEnabled(0, 8, 8), 'host USB3 path entry disabled after unplug');
  Check((Sim[0].Adapters[8].Space[SimProtocolCapability + Usb3Cs0] and Usb3Cs0PathEnable) = 0,
    'host USB3 adapter disabled after unplug');
  ReleaseTunnel(Topology, Usb3);
  RemoveRouter(Topology, 2);
  RemoveRouter(Topology, 1);
  CheckNumber(Topology.Routers[0].Adapters[1].RemoteRouter, Usb4NoRouter, 'host lane unlinked');
  CheckNumber(Topology.Routers[0].Adapters[1].OutputHops.Count, 0, 'no HopIDs left on the host lane');
  CheckNumber(FindRouter(Topology, 1), -1, 'router 1 forgotten');
end;

{ A stop of the host interface's driver (Usb4.Teardown): tunnels to the
  deepest routers first, DisplayPort, USB3, PCIe at the same depth;
  then the device routers, deepest first. Host (slot 0), a dock (route
  1, slot 1), a display behind the dock (route 0301h, slot 2) and a
  second device on the host's other port (route 3, slot 3). }
var
  TeardownTopology: TUsb4Topology;
  TeardownTunnels: array[0..7] of TUsb4Tunnel;
  TeardownUsed: array[0..7] of Boolean;

procedure SetTeardownTunnel(Index: Integer; Kind: TUsb4TunnelKind; Target: Integer);
begin
  FillChar(TeardownTunnels[Index], SizeOf(TUsb4Tunnel), 0);
  TeardownTunnels[Index].Kind := Kind;
  TeardownTunnels[Index].SourceRouter := 0;
  TeardownTunnels[Index].TargetRouter := Target;
  TeardownUsed[Index] := True;
end;

procedure TestTeardownOrder;
var
  Order: array[0..15] of Integer;
  Count: Integer;
  Dock: Integer;
  Display: Integer;
  Second: Integer;
  Position: Integer;
begin
  ClearTopology(TeardownTopology);
  AddRouter(TeardownTopology, 0, -1);
  Dock := AddRouter(TeardownTopology, 1, 0);
  Display := AddRouter(TeardownTopology, $0301, Dock);
  Second := AddRouter(TeardownTopology, 3, 0);
  CheckNumber(Display, 2, 'teardown: the display router''s slot');
  FillChar(TeardownUsed, SizeOf(TeardownUsed), 0);
  SetTeardownTunnel(0, TunnelPcie, Dock);
  SetTeardownTunnel(1, TunnelUsb3, Dock);
  SetTeardownTunnel(2, TunnelDisplayPort, Dock);
  SetTeardownTunnel(3, TunnelPcie, Display);
  SetTeardownTunnel(5, TunnelDisplayPort, Display);
  SetTeardownTunnel(6, TunnelUsb3, Second);
  { Slot 4 free, slot 7 unused. }
  Count := OrderTunnelTeardown(TeardownTopology, TeardownTunnels, TeardownUsed, Order);
  CheckNumber(Count, 6, 'teardown: every tunnel in use');
  CheckNumber(Order[0], 5, 'teardown: the deepest router''s DisplayPort first');
  CheckNumber(Order[1], 3, 'teardown: then its PCIe');
  CheckNumber(Order[2], 2, 'teardown: at depth 1, DisplayPort first');
  CheckNumber(Order[3], 1, 'teardown: then the dock''s USB3');
  CheckNumber(Order[4], 6, 'teardown: then the second device''s USB3 (slot order)');
  CheckNumber(Order[5], 0, 'teardown: the dock''s PCIe last');
  for Position := 0 to Count - 1 do
    Check(TeardownUsed[Order[Position]], 'teardown: only tunnels in use');

  Count := OrderRouterRemoval(TeardownTopology, Order);
  CheckNumber(Count, 3, 'teardown: three device routers');
  CheckNumber(Order[0], Display, 'teardown: the router below the dock first');
  Check(((Order[1] = Dock) and (Order[2] = Second)) or ((Order[1] = Second) and (Order[2] = Dock)),
    'teardown: then the routers on the host''s ports');
  for Position := 0 to Count - 1 do
    Check(Order[Position] <> 0, 'teardown: the host router is never removed');

  { Nothing in use: nothing to do. }
  FillChar(TeardownUsed, SizeOf(TeardownUsed), 0);
  CheckNumber(OrderTunnelTeardown(TeardownTopology, TeardownTunnels, TeardownUsed, Order), 0,
    'teardown: no tunnels, nothing to end');
end;

begin
  TestChecksums;
  TestControlPackets;
  TestRoutes;
  TestCapabilities;
  TestDrom;
  TestRings;
  TestRouterSetup;
  TestPaths;
  TestTunnels;
  TestTeardownOrder;
  if Failures > 0 then
  begin
    WriteLn('USB4 TEST: ', Failures, ' failure(s)');
    Halt(1);
  end;
  WriteLn('USB4 TEST: all checks passed');
end.
