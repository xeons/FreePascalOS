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
  A PCI function's capabilities, from its configuration space: the
  list starting at 34h (power management, MSI, MSI-X, PCI Express with
  its link's speed and width) and PCI Express's extended list from 100h
  (resizable BARs, AER, SR-IOV, L1 substates...). Each is named with its
  offset; those a graphics driver needs are decoded.

  The lists come from the device: a loop or an offset outside the space
  ends them.
}
unit HardwareReport.PciCapabilities;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer;

procedure DescribePciCapabilities(Writer: TReportWriter; const Configuration: TBytes; ConfigurationBytes: Integer);

{ The PCI Express link speed of encoding Code ("8 GT/s", PCIe 3). }
function LinkSpeedText(Code: Integer): string;
{ "MSI-X", "PCI Express"; "advanced error reporting". }
function StandardCapabilityName(Id: Byte): string;
function ExtendedCapabilityName(Id: Word): string;

implementation

const
  CapabilitiesPointer = $34;
  StatusRegister = $06;
  StatusHasCapabilities = $0010;
  ExtendedCapabilitiesStart = $100;
  MaximumCapabilities = 64;

  CapabilityPowerManagement = $01;
  CapabilityMessageInterrupts = $05;
  CapabilityVendorSpecific = $09;
  CapabilityExpress = $10;
  CapabilityExtendedMessageInterrupts = $11;

  ExtendedResizableBar = $0015;

function LinkSpeedText(Code: Integer): string;
begin
  case Code of
    1: Result := '2.5 GT/s (PCIe 1)';
    2: Result := '5 GT/s (PCIe 2)';
    3: Result := '8 GT/s (PCIe 3)';
    4: Result := '16 GT/s (PCIe 4)';
    5: Result := '32 GT/s (PCIe 5)';
    6: Result := '64 GT/s (PCIe 6)';
  else
    Result := 'speed code ' + IntToStr(Code);
  end;
end;

function StandardCapabilityName(Id: Byte): string;
begin
  case Id of
    $01: Result := 'power management';
    $02: Result := 'AGP';
    $03: Result := 'vital product data';
    $04: Result := 'slot identification';
    $05: Result := 'MSI';
    $06: Result := 'CompactPCI hot swap';
    $07: Result := 'PCI-X';
    $08: Result := 'HyperTransport';
    $09: Result := 'vendor specific';
    $0A: Result := 'debug port';
    $0C: Result := 'PCI hot plug';
    $0D: Result := 'bridge subsystem IDs';
    $0E: Result := 'AGP 8x';
    $0F: Result := 'secure device';
    $10: Result := 'PCI Express';
    $11: Result := 'MSI-X';
    $12: Result := 'SATA';
    $13: Result := 'advanced features';
    $14: Result := 'enhanced allocation';
  else
    Result := 'capability ' + Hex(Id, 2) + 'h';
  end;
end;

function ExtendedCapabilityName(Id: Word): string;
begin
  case Id of
    $0001: Result := 'advanced error reporting';
    $0002, $0009: Result := 'virtual channel';
    $0003: Result := 'device serial number';
    $0004: Result := 'power budgeting';
    $0005: Result := 'root complex link declaration';
    $0006: Result := 'root complex internal link control';
    $0007: Result := 'root complex event collector';
    $0008: Result := 'multi-function virtual channel';
    $000A: Result := 'root complex register block';
    $000B: Result := 'vendor specific (VSEC)';
    $000D: Result := 'access control services';
    $000E: Result := 'alternative routing ID';
    $000F: Result := 'address translation services';
    $0010: Result := 'SR-IOV';
    $0011: Result := 'MR-IOV';
    $0012: Result := 'multicast';
    $0013: Result := 'page request';
    $0015: Result := 'resizable BAR';
    $0016: Result := 'dynamic power allocation';
    $0017: Result := 'TPH requester';
    $0018: Result := 'latency tolerance reporting';
    $0019: Result := 'secondary PCI Express';
    $001A: Result := 'protocol multiplexing';
    $001B: Result := 'PASID';
    $001C: Result := 'LN requester';
    $001D: Result := 'downstream port containment';
    $001E: Result := 'L1 PM substates';
    $001F: Result := 'precision time measurement';
    $0023: Result := 'designated vendor specific (DVSEC)';
    $0024: Result := 'VF resizable BAR';
    $0025: Result := 'data link feature';
    $0026: Result := 'physical layer 16 GT/s';
    $0027: Result := 'lane margining at the receiver';
    $002A: Result := 'physical layer 32 GT/s';
    $0031: Result := 'physical layer 64 GT/s';
  else
    Result := 'extended capability ' + Hex(Id, 4) + 'h';
  end;
end;

function PortTypeText(PortType: Integer): string;
begin
  case PortType of
    0: Result := 'endpoint';
    1: Result := 'legacy endpoint';
    4: Result := 'root port';
    5: Result := 'switch upstream port';
    6: Result := 'switch downstream port';
    7: Result := 'PCIe to PCI bridge';
    8: Result := 'PCI to PCIe bridge';
    9: Result := 'root complex integrated endpoint';
    10: Result := 'root complex event collector';
  else
    Result := 'type ' + IntToStr(PortType);
  end;
end;

procedure DescribePowerManagement(Writer: TReportWriter; const Configuration: TBytes; Offset: Integer);
var
  Capabilities: Word;
  ControlStatus: Word;
  States: string;
begin
  Capabilities := ReadWord(Configuration, Offset + 2);
  ControlStatus := ReadWord(Configuration, Offset + 4);
  States := 'D0';
  if (Capabilities and $0200) <> 0 then
    States := States + ' D1';
  if (Capabilities and $0400) <> 0 then
    States := States + ' D2';
  States := States + ' D3hot';
  Writer.Line(Format('      version %d, states %s, now D%d%s', [Capabilities and 7, States, ControlStatus and 3,
    BoolToStr((ControlStatus and $0008) <> 0, ', no soft reset', '')]));
end;

procedure DescribeMessageInterrupts(Writer: TReportWriter; const Configuration: TBytes; Offset: Integer);
var
  Control: Word;
begin
  Control := ReadWord(Configuration, Offset + 2);
  Writer.Line(Format('      %s, %d vector(s) capable, %d enabled%s%s', [
    BoolToStr((Control and 1) <> 0, 'enabled', 'disabled'), 1 shl ((Control shr 1) and 7),
    1 shl ((Control shr 4) and 7), BoolToStr((Control and $80) <> 0, ', 64-bit', ''),
    BoolToStr((Control and $100) <> 0, ', per-vector masking', '')]));
end;

procedure DescribeExtendedMessageInterrupts(Writer: TReportWriter; const Configuration: TBytes; Offset: Integer);
var
  Control: Word;
  Table: LongWord;
  PendingBits: LongWord;
begin
  Control := ReadWord(Configuration, Offset + 2);
  Table := ReadLong(Configuration, Offset + 4);
  PendingBits := ReadLong(Configuration, Offset + 8);
  Writer.Line(Format('      %s%s, %d vectors, table in BAR %d at %sh, pending bits in BAR %d at %sh', [
    BoolToStr((Control and $8000) <> 0, 'enabled', 'disabled'), BoolToStr((Control and $4000) <> 0, ' (masked)', ''),
    (Control and $7FF) + 1, Table and 7, Hex(Table and not LongWord(7), 1), PendingBits and 7,
    Hex(PendingBits and not LongWord(7), 1)]));
end;

procedure DescribeExpress(Writer: TReportWriter; const Configuration: TBytes; Offset: Integer);
var
  ExpressCapabilities: Word;
  DeviceCapabilities: LongWord;
  DeviceControl: Word;
  LinkCapabilities: LongWord;
  LinkControl: Word;
  LinkStatus: Word;
  LinkCapabilities2: LongWord;
  Speeds: string;
  Bit: Integer;
  PortType: Integer;
const
  AspmNames: array[0..3] of string = ('none', 'L0s', 'L1', 'L0s and L1');
begin
  ExpressCapabilities := ReadWord(Configuration, Offset + 2);
  DeviceCapabilities := ReadLong(Configuration, Offset + 4);
  DeviceControl := ReadWord(Configuration, Offset + 8);
  LinkCapabilities := ReadLong(Configuration, Offset + $0C);
  LinkControl := ReadWord(Configuration, Offset + $10);
  LinkStatus := ReadWord(Configuration, Offset + $12);
  PortType := (ExpressCapabilities shr 4) and $F;
  Writer.Line(Format('      version %d, %s, max payload %d bytes (set %d), max read request %d bytes', [
    ExpressCapabilities and $F, PortTypeText(PortType), 128 shl (DeviceCapabilities and 7),
    128 shl ((DeviceControl shr 5) and 7), 128 shl ((DeviceControl shr 12) and 7)]));
  { Integrated endpoints have no link. }
  if PortType in [9, 10] then
    Exit;
  Writer.Line(Format('      link: up to %s x%d, now %s x%d; ASPM supported %s, enabled %s; port %d', [
    LinkSpeedText(LinkCapabilities and $F), (LinkCapabilities shr 4) and $3F, LinkSpeedText(LinkStatus and $F),
    (LinkStatus shr 4) and $3F, AspmNames[(LinkCapabilities shr 10) and 3], AspmNames[LinkControl and 3],
    LinkCapabilities shr 24]));
  if ReadByte(Configuration, Offset + 2) and $F >= 2 then
  begin
    LinkCapabilities2 := ReadLong(Configuration, Offset + $2C);
    Speeds := '';
    for Bit := 1 to 7 do
      if (LinkCapabilities2 and (LongWord(1) shl Bit)) <> 0 then
      begin
        if Speeds <> '' then
          Speeds := Speeds + ', ';
        Speeds := Speeds + LinkSpeedText(Bit);
      end;
    if Speeds <> '' then
      Writer.Line('      link speeds: ' + Speeds);
  end;
end;

{ Bit N of a resizable BAR's sizes (from bit 4) is 2^(N - 4) MiB. }
function ResizableSizeText(Exponent: Integer): string;
begin
  if Exponent >= 10 then
    Result := IntToStr(QWord(1) shl (Exponent - 10)) + ' GiB'
  else
    Result := IntToStr(QWord(1) shl Exponent) + ' MiB';
end;

procedure DescribeResizableBars(Writer: TReportWriter; const Configuration: TBytes; Offset: Integer);
var
  Count: Integer;
  Entry: Integer;
  Supported: LongWord;
  Control: LongWord;
  Sizes: string;
  Bit: Integer;
begin
  Count := (ReadLong(Configuration, Offset + 8) shr 5) and 7;
  for Entry := 0 to Count - 1 do
  begin
    Supported := ReadLong(Configuration, Offset + 4 + Entry * 8);
    Control := ReadLong(Configuration, Offset + 8 + Entry * 8);
    Sizes := '';
    for Bit := 4 to 31 do
      if (Supported and (LongWord(1) shl Bit)) <> 0 then
      begin
        if Sizes <> '' then
          Sizes := Sizes + ' ';
        Sizes := Sizes + ResizableSizeText(Bit - 4);
      end;
    Writer.Line(Format('      BAR %d: now %s; can be %s', [Control and 7, ResizableSizeText((Control shr 8) and $3F),
      Sizes]));
  end;
end;

procedure DescribeStandardList(Writer: TReportWriter; const Configuration: TBytes);
var
  Offset: Integer;
  Id: Byte;
  Seen: Integer;
begin
  if (ReadWord(Configuration, StatusRegister) and StatusHasCapabilities) = 0 then
    Exit;
  Offset := ReadByte(Configuration, CapabilitiesPointer) and $FC;
  Seen := 0;
  while (Offset >= $40) and (Offset < 256) and (Seen < MaximumCapabilities) do
  begin
    Id := ReadByte(Configuration, Offset);
    Writer.Line(Format('    [%sh] %s', [Hex(Offset, 2), StandardCapabilityName(Id)]));
    case Id of
      CapabilityPowerManagement: DescribePowerManagement(Writer, Configuration, Offset);
      CapabilityMessageInterrupts: DescribeMessageInterrupts(Writer, Configuration, Offset);
      CapabilityExpress: DescribeExpress(Writer, Configuration, Offset);
      CapabilityExtendedMessageInterrupts: DescribeExtendedMessageInterrupts(Writer, Configuration, Offset);
      CapabilityVendorSpecific:
        Writer.Line(Format('      %d bytes', [ReadByte(Configuration, Offset + 2)]));
    end;
    Offset := ReadByte(Configuration, Offset + 1) and $FC;
    Inc(Seen);
  end;
end;

procedure DescribeExtendedList(Writer: TReportWriter; const Configuration: TBytes; ConfigurationBytes: Integer);
var
  Offset: Integer;
  Header: LongWord;
  Id: Word;
  Seen: Integer;
begin
  Offset := ExtendedCapabilitiesStart;
  Seen := 0;
  while (Offset >= ExtendedCapabilitiesStart) and (Offset + 4 <= ConfigurationBytes) and
        (Seen < MaximumCapabilities) do
  begin
    Header := ReadLong(Configuration, Offset);
    if (Header = 0) or (Header = $FFFFFFFF) then
      Exit;
    Id := Header and $FFFF;
    Writer.Line(Format('    [%sh] %s, version %d', [Hex(Offset, 3), ExtendedCapabilityName(Id), (Header shr 16) and $F]));
    if Id = ExtendedResizableBar then
      DescribeResizableBars(Writer, Configuration, Offset);
    Offset := (Header shr 20) and $FFC;
    Inc(Seen);
  end;
end;

procedure DescribePciCapabilities(Writer: TReportWriter; const Configuration: TBytes; ConfigurationBytes: Integer);
begin
  Writer.Line('  Capabilities:');
  DescribeStandardList(Writer, Configuration);
  if ConfigurationBytes > 256 then
    DescribeExtendedList(Writer, Configuration, ConfigurationBytes);
end;

end.
