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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  What the firmware and the kernel say about the machine as a whole:
  its name (SMBIOS), the ACPI tables it gave, its memory map, the
  displays (each with its EDID), and the USB4 domains with their routers
  and tunnels. The displays go under the PCI function whose BAR holds
  their framebuffer when that is known (to root), the USB4 domains under
  their host interface.
}
unit Devices.SystemNodes;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.Model,
  Devices.HardwareReader;

procedure AddMachineNode(Tree: TDeviceTree; Reader: THardwareReader);
procedure AddDisplayNodes(Tree: TDeviceTree; Reader: THardwareReader);
procedure AddUsb4Nodes(Tree: TDeviceTree; Reader: THardwareReader);
{ The EDID's manufacturer code and monitor name ("DEL", "DELL U2720Q"). }
function EdidMonitorName(const Edid: array of Byte): string;

implementation

uses
  Classes,
  HardwareReport.Smbios,
  HardwareReport.Writer,
  Devices.PciNodes;

const
  MaximumListed = 1024;
  SmbiosTypeFirmware = 0;
  SmbiosTypeSystem = 1;
  SmbiosTypeBoard = 2;

function TextOf(const Characters: array of Char): string;
begin
  SetString(Result, PChar(@Characters[0]), StrLen(PChar(@Characters[0])));
end;

function MemoryKindName(Kind: LongWord): string;
begin
  case Kind of
    1: Result := 'usable';
    2: Result := 'reserved';
    3: Result := 'ACPI reclaimable';
    4: Result := 'ACPI non-volatile';
    5: Result := 'bad';
    6: Result := 'firmware runtime code';
    7: Result := 'firmware runtime data';
    8: Result := 'memory-mapped I/O';
    9: Result := 'kernel and boot data';
  else
    Result := 'kind ' + IntToStr(Kind);
  end;
end;

procedure AddMachineNode(Tree: TDeviceTree; Reader: THardwareReader);
var
  Root: TDeviceNode;
  Item: TBytes;
  Maker, Product, Version: string;
  Index: QWord;
  Header: TBytes;
  Signature: string;
  Tables: string;
  Region: TAbiMemoryRegion;
  Usable: QWord;
  RegionCount: Integer;
begin
  Root := Tree.Root;
  if Reader.ReadItem(HardwareDataSmbios, 0, Item) = ErrorNone then
  begin
    Maker := SmbiosText(Item, SmbiosTypeSystem, 4);
    Product := SmbiosText(Item, SmbiosTypeSystem, 5);
    Version := SmbiosText(Item, SmbiosTypeSystem, 6);
    if (Maker <> '') or (Product <> '') then
      Tree.MachineName := Trim(Maker + ' ' + Product);
    Root.AddProperty('System maker', Maker);
    Root.AddProperty('System product', Product);
    Root.AddProperty('System version', Version);
    Root.AddProperty('Board', Trim(SmbiosText(Item, SmbiosTypeBoard, 4) + ' ' + SmbiosText(Item, SmbiosTypeBoard, 5)));
    Root.AddProperty('Firmware', Trim(SmbiosText(Item, SmbiosTypeFirmware, 4) + ' ' +
      SmbiosText(Item, SmbiosTypeFirmware, 5) + ' ' + SmbiosText(Item, SmbiosTypeFirmware, 8)));
    Root.AddProperty('Serial number', SmbiosText(Item, SmbiosTypeSystem, 7), True);
  end
  else
    Root.Details.Add('SMBIOS: shown to root only, or the firmware has none.');
  if Tree.MachineName <> '' then
    Root.Name := Tree.MachineName;
  Tables := '';
  Index := 0;
  while (Index < MaximumListed) and (Reader.ReadItem(HardwareDataAcpiTable, Index, Header) = ErrorNone) do
  begin
    Signature := AsciiText(Header, 0, 4);
    if Tables <> '' then
      Tables := Tables + ' ';
    Tables := Tables + Signature;
    Root.Details.Add(Format('ACPI table %s: %d bytes, revision %d, OEM "%s" "%s"', [Signature, ReadLong(Header, 4),
      ReadByte(Header, 8), Trim(AsciiText(Header, 10, 6)), Trim(AsciiText(Header, 16, 8))]));
    Inc(Index);
  end;
  if Tables <> '' then
    Root.AddProperty('ACPI tables', Tables);
  Usable := 0;
  RegionCount := 0;
  Index := 0;
  while (Index < MaximumListed) and
        (Reader.ReadRecord(HardwareDataMemoryRegion, Index, Region, SizeOf(Region)) = ErrorNone) do
  begin
    if Region.Kind = 1 then
      Inc(Usable, Region.PageCount * 4096);
    Root.Details.Add(Format('Memory %.16xh, %s: %s', [Region.PhysicalStart, SizeWords(Region.PageCount * 4096),
      MemoryKindName(Region.Kind)]));
    Inc(RegionCount);
    Inc(Index);
  end;
  if RegionCount > 0 then
    Root.AddProperty('Memory', Format('%s usable in %d regions of the memory map', [SizeWords(Usable), RegionCount]));
end;

function EdidMonitorName(const Edid: array of Byte): string;
var
  Code: Word;
  Descriptor: Integer;
  Start: Integer;
  Index: Integer;
  Name: string;
begin
  Result := '';
  if Length(Edid) < 128 then
    Exit;
  Code := (Word(Edid[8]) shl 8) or Edid[9];
  Result := Chr(Ord('A') - 1 + ((Code shr 10) and 31)) + Chr(Ord('A') - 1 + ((Code shr 5) and 31)) +
    Chr(Ord('A') - 1 + (Code and 31));
  for Descriptor := 0 to 3 do
  begin
    Start := 54 + Descriptor * 18;
    if (Edid[Start] = 0) and (Edid[Start + 1] = 0) and (Edid[Start + 3] = $FC) then
    begin
      Name := '';
      for Index := Start + 5 to Start + 17 do
      begin
        if Edid[Index] = 10 then
          Break;
        if Edid[Index] in [32..126] then
          Name := Name + Chr(Edid[Index]);
      end;
      Name := Trim(Name);
      if Name <> '' then
        Result := Result + ' ' + Name;
    end;
  end;
end;

{ The PCI function with a memory BAR holding Physical, or nil. }
function HolderOf(Tree: TDeviceTree; Physical: QWord): TDeviceNode;
var
  Index: Integer;
  Position: Integer;
  Resource: TDeviceResource;
begin
  for Index := 0 to Tree.Count - 1 do
    if Tree[Index].Bus = BusPci then
      for Position := 0 to Tree[Index].ResourceCount - 1 do
      begin
        Resource := Tree[Index].Resources[Position];
        if (Resource.Kind = ResourceMemory) and Resource.HasAddress and (Physical >= Resource.Start) and
           (Physical - Resource.Start < Resource.Length) then
          Exit(Tree[Index]);
      end;
  Result := nil;
end;

procedure AddHexLines(Node: TDeviceNode; const Bytes: TBytes);
var
  Writer: TReportWriter;
begin
  Writer := TReportWriter.Create('');
  try
    Writer.HexDump(Bytes, Length(Bytes), '  ');
    Node.Details.AddStrings(Writer.Lines);
  finally
    Writer.Free;
  end;
end;

procedure AddDisplayNodes(Tree: TDeviceTree; Reader: THardwareReader);
var
  Index: QWord;
  Display: TAbiDisplayDescription;
  Node: TDeviceNode;
  Holder: TDeviceNode;
  Monitor: string;
begin
  Index := 0;
  while (Index < 64) and (Reader.ReadRecord(HardwareDataDisplay, Index, Display, SizeOf(Display)) = ErrorNone) do
  begin
    Node := TDeviceNode.Create('display/' + IntToStr(Index), BusDisplay);
    Node.Groups := [GroupDisplay];
    Node.Driver := TextOf(Display.DriverName);
    Monitor := '';
    if Display.HasEdid <> 0 then
      Monitor := EdidMonitorName(Display.Edid);
    if Monitor <> '' then
      Node.Name := Format('Display %d: %s', [Index, Monitor])
    else
      Node.Name := Format('Display %d', [Index]);
    Node.NameSource := 'its EDID';
    Node.Location := 'display output ' + IntToStr(Index);
    Node.Status := StatusStarted;
    Node.StatusText := 'driven by ' + Node.Driver;
    Node.AddProperty('Mode', Format('%d x %d', [Display.Width, Display.Height]));
    if (Display.MaximumWidth > 0) and (Display.MaximumHeight > 0) then
      Node.AddProperty('Largest mode', Format('%d x %d', [Display.MaximumWidth, Display.MaximumHeight]));
    if Display.WidthMillimetres > 0 then
      Node.AddProperty('Size', Format('%d x %d mm', [Display.WidthMillimetres, Display.HeightMillimetres]));
    if Display.Dpi > 0 then
      Node.AddProperty('Dots per inch', IntToStr(Display.Dpi));
    Node.AddProperty('Framebuffer', SizeWords(Display.FramebufferBytes));
    if Display.HasEdid <> 0 then
    begin
      Node.AddProperty('EDID', Format('version %d.%d', [Display.Edid[18], Display.Edid[19]]));
      Node.Identifiers.Add(Format('edid:%s%.2x%.2x', [Copy(EdidMonitorName(Display.Edid), 1, 3), Display.Edid[11],
        Display.Edid[10]]));
      Node.DetailsSensitive := True;
      Node.Details.Add('EDID base block:');
      AddHexLines(Node, BytesOf(@Display.Edid[0], 128));
    end;
    if Display.FramebufferPhysical <> 0 then
    begin
      Node.AddResource(ResourceMemory, Display.FramebufferPhysical, Display.FramebufferBytes, True, 'framebuffer');
      Holder := HolderOf(Tree, Display.FramebufferPhysical);
    end
    else
      Holder := nil;
    if Holder <> nil then
      Node.ParentId := Holder.Id
    else
      Node.ParentId := RootNodeId;
    Node.LogTags.Add('display');
    if Node.Driver <> '' then
      Node.LogTags.Add(Node.Driver);
    Tree.Add(Node);
    Inc(Index);
  end;
end;

function DomainStateText(State: LongWord): string;
begin
  case State of
    Usb4DomainStarting: Result := 'starting';
    Usb4DomainRunning: Result := 'running';
    Usb4DomainLeftToFirmware: Result := 'left to the firmware''s connection manager';
    Usb4DomainFailed: Result := 'failed';
    Usb4DomainDisabled: Result := 'turned off (usb4=off)';
    Usb4DomainStopped: Result := 'stopped';
  else
    Result := 'state ' + IntToStr(State);
  end;
end;

function TunnelKindText(Kind: LongWord): string;
begin
  case Kind of
    Usb4TunnelPcie: Result := 'PCIe';
    Usb4TunnelUsb3: Result := 'USB3';
    Usb4TunnelDisplayPort: Result := 'DisplayPort';
  else
    Result := 'kind ' + IntToStr(Kind);
  end;
end;

function TunnelStateText(State: LongWord): string;
begin
  case State of
    Usb4TunnelPlanned: Result := 'planned';
    Usb4TunnelWaitingForDisplay: Result := 'waiting for a display';
    Usb4TunnelActive: Result := 'active';
    Usb4TunnelFailed: Result := 'failed';
    Usb4TunnelInactive: Result := 'inactive';
  else
    Result := 'state ' + IntToStr(State);
  end;
end;

procedure AddUsb4Nodes(Tree: TDeviceTree; Reader: THardwareReader);
var
  Index: QWord;
  Domain: TAbiUsb4Domain;
  Router: TAbiUsb4Router;
  Tunnel: TAbiUsb4Tunnel;
  Node: TDeviceNode;
  RouterNode: TDeviceNode;
  DomainId: string;
begin
  Index := 0;
  while (Index < 16) and (Reader.ReadRecord(HardwareDataUsb4Domain, Index, Domain, SizeOf(Domain)) = ErrorNone) do
  begin
    DomainId := 'usb4/' + IntToStr(Domain.Domain);
    Node := TDeviceNode.Create(DomainId, BusUsb4);
    Node.Name := 'USB4 domain ' + IntToStr(Domain.Domain);
    Node.NameSource := 'the connection manager';
    Node.Location := Format('host interface %.4x:%.2x:%.2x.%d', [Domain.PciSegment, Domain.PciBus, Domain.PciDevice,
      Domain.PciFunction]);
    Node.Groups := [GroupUsbControllers];
    Node.IsBus := True;
    Node.ParentId := PciNodeId(Domain.PciSegment, Domain.PciBus, Domain.PciDevice, Domain.PciFunction);
    if Tree.Find(Node.ParentId) = nil then
      Node.ParentId := RootNodeId;
    Node.Driver := 'usb4';
    Node.DriverImplied := True;
    if Domain.State = Usb4DomainRunning then
      Node.Status := StatusStarted
    else
      Node.Status := StatusNotKnown;
    Node.StatusText := DomainStateText(Domain.State);
    if TextOf(Domain.StatusText) <> '' then
      Node.StatusText := Node.StatusText + ': ' + TextOf(Domain.StatusText);
    Node.AddProperty('Routers', IntToStr(Domain.RouterCount));
    Node.AddProperty('Tunnels', IntToStr(Domain.TunnelCount));
    Node.AddProperty('Interrupts', TextOf(Domain.InterruptKind));
    Node.AddProperty('Power', TextOf(Domain.PowerText));
    Node.AddProperty('Frames', Format('%d sent, %d received, %d damaged', [Domain.FramesSent, Domain.FramesReceived,
      Domain.FramesDamaged]));
    Node.LogTags.Add('usb4');
    Tree.Add(Node);
    Inc(Index);
  end;
  Index := 0;
  while (Index < MaximumListed) and
        (Reader.ReadRecord(HardwareDataUsb4Router, Index, Router, SizeOf(Router)) = ErrorNone) do
  begin
    RouterNode := TDeviceNode.Create(Format('usb4/%d/%x', [Router.Domain, Router.Route]), BusUsb4);
    if Router.Depth = 0 then
      RouterNode.Name := 'USB4 host router'
    else if (TextOf(Router.VendorName) <> '') or (TextOf(Router.DeviceName) <> '') then
      RouterNode.Name := Trim(TextOf(Router.VendorName) + ' ' + TextOf(Router.DeviceName))
    else
      RouterNode.Name := Format('USB4 router %.4x:%.4x', [Router.VendorId, Router.DeviceId]);
    RouterNode.NameSource := 'the router''s DROM';
    RouterNode.Location := Format('domain %d, route %xh', [Router.Domain, Router.Route]);
    RouterNode.Groups := [GroupUsbControllers];
    RouterNode.IsBus := True;
    RouterNode.ParentId := 'usb4/' + IntToStr(Router.Domain);
    RouterNode.Status := StatusStarted;
    RouterNode.StatusText := 'enumerated by the connection manager';
    RouterNode.Identifiers.Add(Format('usb4:v%.4Xd%.4X', [Router.VendorId, Router.DeviceId]));
    RouterNode.AddProperty('Unique ID', Format('%.16x', [Router.Uid]), True);
    if Router.Depth > 0 then
      RouterNode.AddProperty('Link', Format('generation %d, %d lanes of %d Gb/s', [Router.LinkGeneration,
        Router.LinkLanes, Router.LinkGigabitsPerLane]));
    RouterNode.AddProperty('Adapters', IntToStr(Router.AdapterCount));
    if Router.PciePending <> 0 then
      RouterNode.AddProperty('PCIe tunnel', 'waiting for approval')
    else if Router.PcieApproved <> 0 then
      RouterNode.AddProperty('PCIe tunnel', 'allowed');
    RouterNode.LogTags.Add('usb4');
    Tree.Add(RouterNode);
    Inc(Index);
  end;
  Index := 0;
  while (Index < MaximumListed) and
        (Reader.ReadRecord(HardwareDataUsb4Tunnel, Index, Tunnel, SizeOf(Tunnel)) = ErrorNone) do
  begin
    Node := Tree.Find('usb4/' + IntToStr(Tunnel.Domain));
    if Node <> nil then
      Node.Details.Add(Format('%s tunnel %xh:%d to %xh:%d: %s, %d/%d Mb/s %s', [TunnelKindText(Tunnel.Kind),
        Tunnel.SourceRoute, Tunnel.SourceAdapter, Tunnel.TargetRoute, Tunnel.TargetAdapter,
        TunnelStateText(Tunnel.State), Tunnel.BandwidthDown, Tunnel.BandwidthUp, TextOf(Tunnel.Note)]));
    Inc(Index);
  end;
end;

end.
