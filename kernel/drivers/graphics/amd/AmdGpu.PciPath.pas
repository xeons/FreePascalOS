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
  Whether an AMD GPU can be reached before anything touches its
  registers (docs/architecture/amd-graphics.md, "A discrete GPU on a laptop"): the
  bridges between it and the host bridge (on a laptop's RX 7700S the
  root port 00:01.1 and the two ports of the Navi switch) found by
  their bus numbers, each with its memory decoding on, its link up and
  windows that forward the GPU's register BAR; the function answering
  with its own ids, in D0, with its memory decoding on. Only
  configuration space is read; everything found is logged, so a boot
  that stops later still says what the path looked like.

  A GPU behind a link that is down, a bridge that does not forward its
  registers, or a function that does not answer is left alone: a read
  of its registers would at best give all ones, and on some laptops an
  access to a powered-off GPU makes the platform stop or power off. A
  function in D1-D3 is reported as powered down: AmdGpu.PlatformPower
  may bring it to D0 when the options ask for its registers.
}
unit AmdGpu.PciPath;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

type
  TAmdPathVerdict = (
    AmdPathReachable,
    { Everything up to the function is fine, but it is not in D0. }
    AmdPathPoweredDown,
    AmdPathUnreachable);

{ Walks the path from Gpu up to its root port (setting
  Gpu^.UpstreamBridges and Gpu^.PowerState) and checks it with the
  register BAR at Gpu^.RegistersPhysical. Quiet: no log lines (the
  hardware report). }
function CheckAmdPciPath(Gpu: PAmdGpu; Quiet: Boolean): TAmdPathVerdict;

{ The function's PCI power state (D0-D3; D0 when it has no power
  management capability). }
function ReadAmdPowerState(Gpu: PAmdGpu): LongInt;

implementation

uses
  Io.Pci,
  Debug.Output,
  AmdGpu.BusPath,
  AmdGpu.Log;

const
  HeaderTypeMask = $7F;
  HeaderTypeBridge = 1;
  PciCapabilityPowerManagement = 1;

{ The bridge whose secondary bus is Bus on Segment, or nil. }
function FindBridgeAbove(Segment: Word; Bus: Byte): PPciDevice;
var
  Index: LongInt;
  Candidate: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Candidate := PciDeviceAt(Index);
    if (Candidate^.Segment = Segment) and ((Candidate^.HeaderType and HeaderTypeMask) = HeaderTypeBridge) and
       (Candidate^.Bus <> Bus) and (PciRead8(Candidate, BridgeSecondaryBus) = Bus) then
      Exit(Candidate);
  end;
  Result := nil;
end;

procedure WriteAddress(Device: PPciDevice);
begin
  DebugWriteHex(Device^.Segment, 4);
  DebugWrite(':');
  DebugWriteHex(Device^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Device, 2);
  DebugWrite('.');
  DebugWriteHex(Device^.FunctionNumber, 1);
end;

function PortTypeName(PortType: LongWord): PChar;
begin
  case PortType of
    ExpressTypeRootPort: Result := 'root port';
    ExpressTypeUpstreamPort: Result := 'switch upstream port';
    ExpressTypeDownstreamPort: Result := 'switch downstream port';
  else
    Result := 'bridge';
  end;
end;

function LinkSpeedName(Speed: LongWord): PChar;
begin
  case Speed of
    1: Result := '2.5 GT/s';
    2: Result := '5 GT/s';
    3: Result := '8 GT/s';
    4: Result := '16 GT/s';
    5: Result := '32 GT/s';
    6: Result := '64 GT/s';
  else
    Result := '? GT/s';
  end;
end;

function PowerStateOf(Device: PPciDevice): LongInt;
var
  Capability: Word;
begin
  Capability := FindPciCapability(Device, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit(0);
  Result := PciPowerStateOf(PciRead16(Device, Capability + PowerManagementControlStatus));
end;

function ReadAmdPowerState(Gpu: PAmdGpu): LongInt;
begin
  Result := PowerStateOf(Gpu^.Pci);
end;

procedure TranslateWindows(Segment: Word; var Windows: TAmdBridgeWindows);
var
  Moved: QWord;
begin
  Moved := TranslateBusAddress(Segment, Windows.MemoryBase);
  Windows.MemoryLimit := Windows.MemoryLimit + (Moved - Windows.MemoryBase);
  Windows.MemoryBase := Moved;
  Moved := TranslateBusAddress(Segment, Windows.PrefetchableBase);
  Windows.PrefetchableLimit := Windows.PrefetchableLimit + (Moved - Windows.PrefetchableBase);
  Windows.PrefetchableBase := Moved;
end;

{ One bridge on the path; False when nothing behind it can answer. }
function CheckBridge(Gpu: PAmdGpu; Bridge: PPciDevice; Quiet: Boolean): Boolean;
var
  Express: Word;
  PortType: LongWord;
  LinkState: TAmdLinkState;
  LinkStatus: Word;
  Windows: TAmdBridgeWindows;
  Command: Word;
  Forwards: Boolean;
  PowerState: LongInt;
begin
  Result := False;
  PowerState := PowerStateOf(Bridge);
  PortType := High(LongWord);
  LinkState := AmdLinkUnknown;
  LinkStatus := 0;
  Express := FindPciCapability(Bridge, PciCapabilityExpress);
  if Express <> 0 then
  begin
    PortType := PciExpressTypeOf(PciRead16(Bridge, Express + ExpressCapabilities));
    LinkStatus := PciRead16(Bridge, Express + ExpressLinkStatus);
    { A root or downstream port's link is the one below it. }
    if (PortType = ExpressTypeRootPort) or (PortType = ExpressTypeDownstreamPort) then
      LinkState := PciLinkStateOf(PciRead32(Bridge, Express + ExpressLinkCapabilities), LinkStatus);
  end;
  Command := PciRead16(Bridge, PciConfigurationCommand);
  DecodeBridgeWindows(PciRead32(Bridge, BridgeMemoryWindow), PciRead32(Bridge, BridgePrefetchableWindow),
    PciRead32(Bridge, BridgePrefetchableBaseUpper), PciRead32(Bridge, BridgePrefetchableLimitUpper), Windows);
  { The windows hold bus addresses; the BAR is where the processor
    reaches it (the same on PCs). }
  TranslateWindows(Bridge^.Segment, Windows);
  Forwards := BridgeForwards(Windows, Gpu^.RegistersPhysical, Gpu^.RegistersBytes);
  if not Quiet then
  begin
    AmdLogBegin(Gpu);
    DebugWrite(PortTypeName(PortType));
    DebugWrite(' ');
    WriteAddress(Bridge);
    DebugWrite(' (');
    DebugWriteHex(Bridge^.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Bridge^.DeviceId, 4);
    DebugWrite('): D');
    DebugWriteDecimal(PowerState);
    DebugWrite(', memory decoding ');
    if (Command and PciCommandMemorySpace) <> 0 then
      DebugWrite('on')
    else
      DebugWrite('OFF');
    case LinkState of
      AmdLinkActive:
        begin
          DebugWrite(', link up x');
          DebugWriteDecimal((LinkStatus shr LinkStatusWidthShift) and LinkStatusWidthMask);
          DebugWrite(' at ');
          DebugWrite(LinkSpeedName(LinkStatus and LinkStatusSpeedMask));
        end;
      AmdLinkDown: DebugWrite(', link DOWN');
    end;
    DebugWrite(', windows 0x');
    DebugWriteHex(Windows.MemoryBase, 1);
    DebugWrite('-0x');
    DebugWriteHex(Windows.MemoryLimit, 1);
    if not Windows.MemoryOpen then
      DebugWrite(' (closed)');
    DebugWrite(' and prefetchable 0x');
    DebugWriteHex(Windows.PrefetchableBase, 1);
    DebugWrite('-0x');
    DebugWriteHex(Windows.PrefetchableLimit, 1);
    if not Windows.PrefetchableOpen then
      DebugWrite(' (closed)');
    if not Forwards then
      DebugWrite('; does NOT forward the register BAR');
    DebugWriteLine('');
    AmdLogEnd;
  end;
  if not PciFunctionAnswers(PciRead32(Bridge, PciConfigurationVendorId)) then
  begin
    if not Quiet then
      AmdLog(Gpu, 'the bridge does not answer: the GPU is out of reach; left alone');
    Exit;
  end;
  if PowerState <> 0 then
  begin
    if not Quiet then
      AmdLog(Gpu, 'the bridge is not in D0, so it forwards nothing to the GPU; left alone');
    Exit;
  end;
  if LinkState = AmdLinkDown then
  begin
    if not Quiet then
      AmdLog(Gpu, 'the link below the port is down (the platform powered the GPU off, D3cold); left alone');
    Exit;
  end;
  if (Command and PciCommandMemorySpace) = 0 then
  begin
    if not Quiet then
      AmdLog(Gpu, 'the bridge''s memory decoding is off (the firmware did not set this path up); left alone');
    Exit;
  end;
  if not Forwards then
  begin
    if not Quiet then
      AmdLog(Gpu, 'the bridge''s windows do not hold the GPU''s register BAR; left alone');
    Exit;
  end;
  Result := True;
end;

function CheckAmdPciPath(Gpu: PAmdGpu; Quiet: Boolean): TAmdPathVerdict;
var
  Bridge: PPciDevice;
  Bus: Byte;
  Index: LongInt;
  Ids: LongWord;
  Command: Word;
begin
  Result := AmdPathUnreachable;
  Gpu^.UpstreamBridgeCount := 0;
  Bus := Gpu^.Pci^.Bus;
  repeat
    Bridge := FindBridgeAbove(Gpu^.Pci^.Segment, Bus);
    if Bridge = nil then
      Break;
    Gpu^.UpstreamBridges[Gpu^.UpstreamBridgeCount] := Bridge;
    Inc(Gpu^.UpstreamBridgeCount);
    Bus := Bridge^.Bus;
  until (Bus = 0) or (Gpu^.UpstreamBridgeCount = MaximumAmdUpstreamBridges);
  { From the root port down, as an access travels. }
  for Index := Gpu^.UpstreamBridgeCount - 1 downto 0 do
    if not CheckBridge(Gpu, Gpu^.UpstreamBridges[Index], Quiet) then
      Exit;
  Ids := PciRead32(Gpu^.Pci, PciConfigurationVendorId);
  if not PciFunctionAnswers(Ids) or (Word(Ids) <> Gpu^.Pci^.VendorId) or (Word(Ids shr 16) <> Gpu^.Pci^.DeviceId) then
  begin
    if not Quiet then
      AmdLogHex(Gpu, 'the GPU''s configuration space does not answer with its ids (reads ', Ids);
    Exit;
  end;
  Gpu^.PowerState := ReadAmdPowerState(Gpu);
  Command := PciRead16(Gpu^.Pci, PciConfigurationCommand);
  if not Quiet then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('PCI power state D');
    DebugWriteDecimal(Gpu^.PowerState);
    DebugWrite(', memory decoding ');
    if (Command and PciCommandMemorySpace) <> 0 then
      DebugWrite('on')
    else
      DebugWrite('off');
    DebugWrite(', bus mastering ');
    if (Command and PciCommandBusMaster) <> 0 then
      DebugWrite('on')
    else
      DebugWrite('off');
    if Gpu^.UpstreamBridgeCount = 0 then
      DebugWrite(', on the host bridge''s bus');
    DebugWriteLine('');
    AmdLogEnd;
  end;
  if (Gpu^.RegistersPhysical = 0) or (Gpu^.RegistersBytes = 0) then
  begin
    if not Quiet then
      AmdLog(Gpu, 'BAR 5 (the registers) is not assigned; left alone');
    Exit;
  end;
  if Gpu^.PowerState <> 0 then
  begin
    if not Quiet then
      AmdLog(Gpu, 'the GPU is not in D0: its registers do not answer until it is powered up');
    Exit(AmdPathPoweredDown);
  end;
  Result := AmdPathReachable;
end;

end.
