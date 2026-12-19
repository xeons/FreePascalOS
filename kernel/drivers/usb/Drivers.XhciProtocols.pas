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
  An xHCI controller's extended capabilities: the list itself, and the
  supported protocol capabilities, which say which root ports are USB 2
  and which USB 3 (xHCI 1.2 section 7.2).

  The extended capabilities follow each other in the controller's
  register space from the offset HCCPARAMS1 gives (in dwords from the
  capability registers); each starts with its ID (bits 0-7) and the
  distance to the next (bits 8-15, in dwords; 0 for the last). The walk
  stops after MaximumExtendedCapabilities, so a controller whose list
  loops cannot hold it.

  A supported protocol capability (ID 2) names a protocol ("USB "), its
  major and minor revision (2.0, 3.0, 3.1, 3.2), the root ports that
  speak it (a first port and a count) and, optionally, its protocol
  speed IDs (PSIs): what each speed value a port reports in PORTSC means
  (a bit rate). A controller with several root hubs (a USB 2 one and a
  USB 3 one, or USB 3 ports in two ranges) has one capability each.
  Without PSIs the default IDs apply: 1 full, 2 low, 3 high, 4 super,
  5 and up super plus. With them, the speed is told from the bit rate:
  up to 1.5 Mb/s low, 12 Mb/s full, 480 Mb/s high, 5 Gb/s super, more
  super plus.

  Plain Pascal with no kernel dependencies past the runtime: the registers are read
  through a routine the caller gives, so the host test can hand it an
  array.
}
unit Drivers.XhciProtocols;

{$mode objfpc}

interface

const
  ExtendedCapabilityLegacySupport = 1;
  ExtendedCapabilitySupportedProtocol = 2;
  MaximumExtendedCapabilities = 64;
  MaximumXhciProtocols = 8;
  MaximumProtocolSpeeds = 16;

type
  { Reads the 32-bit register at Offset from the capability registers. }
  TXhciRegisterReader = function(Context: Pointer; Offset: LongWord): LongWord;

  TXhciProtocol = record
    MajorRevision: Byte;
    MinorRevision: Byte;
    FirstPort: LongWord;
    PortCount: LongWord;
    SpeedCount: LongWord;
    Speeds: array[0..MaximumProtocolSpeeds - 1] of LongWord;
  end;

  TXhciProtocolTable = record
    Count: Integer;
    Protocols: array[0..MaximumXhciProtocols - 1] of TXhciProtocol;
  end;

{ The offset of the first extended capability with ID CapabilityId at
  or after the one at Start (from the capability registers; Start 0:
  from the first); 0 if there is none. FirstOffset is HCCPARAMS1's
  pointer, in bytes. }
function FindXhciExtendedCapability(Read: TXhciRegisterReader; Context: Pointer; FirstOffset: LongWord;
  CapabilityId: LongWord; Start: LongWord): LongWord;
{ Reads every supported protocol capability. }
procedure ReadXhciProtocols(Read: TXhciRegisterReader; Context: Pointer; FirstOffset: LongWord;
  out Table: TXhciProtocolTable);
{ The major USB revision of root port Port (2 or 3), 0 if no capability
  names it. }
function XhciPortMajorRevision(const Table: TXhciProtocolTable; Port: LongWord): LongWord;
{ The speed (Drivers.UsbTopology) that PORTSC's speed value SpeedId means
  on root port Port; 0 for none (SpeedId 0: no device). }
function XhciPortSpeed(const Table: TXhciProtocolTable; Port, SpeedId: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Drivers.UsbTopology;

function NextCapability(Read: TXhciRegisterReader; Context: Pointer; Offset: LongWord): LongWord;
var
  Step: LongWord;
begin
  Step := (Read(Context, Offset) shr 8) and $FF;
  if Step = 0 then
    Result := 0
  else
    Result := Offset + Step * 4;
end;

function FindXhciExtendedCapability(Read: TXhciRegisterReader; Context: Pointer; FirstOffset: LongWord;
  CapabilityId: LongWord; Start: LongWord): LongWord;
var
  Offset: LongWord;
  Steps: Integer;
begin
  if Start = 0 then
    Offset := FirstOffset
  else
    Offset := NextCapability(Read, Context, Start);
  Steps := 0;
  while (Offset <> 0) and (Steps < MaximumExtendedCapabilities) do
  begin
    if (Read(Context, Offset) and $FF) = CapabilityId then
      Exit(Offset);
    Offset := NextCapability(Read, Context, Offset);
    Inc(Steps);
  end;
  Result := 0;
end;

procedure ReadXhciProtocols(Read: TXhciRegisterReader; Context: Pointer; FirstOffset: LongWord;
  out Table: TXhciProtocolTable);
var
  Offset: LongWord;
  Header: LongWord;
  Ports: LongWord;
  Index: LongWord;
  Protocol: ^TXhciProtocol;
  Steps: Integer;
begin
  FillMemory(@Table, SizeOf(Table), 0);
  Offset := FindXhciExtendedCapability(Read, Context, FirstOffset, ExtendedCapabilitySupportedProtocol, 0);
  Steps := 0;
  while (Offset <> 0) and (Table.Count < MaximumXhciProtocols) and (Steps < MaximumExtendedCapabilities) do
  begin
    Header := Read(Context, Offset);
    Ports := Read(Context, Offset + 8);
    Protocol := @Table.Protocols[Table.Count];
    Protocol^.MajorRevision := Header shr 24;
    Protocol^.MinorRevision := (Header shr 16) and $FF;
    Protocol^.FirstPort := Ports and $FF;
    Protocol^.PortCount := (Ports shr 8) and $FF;
    Protocol^.SpeedCount := Ports shr 28;
    if Protocol^.SpeedCount > MaximumProtocolSpeeds then
      Protocol^.SpeedCount := MaximumProtocolSpeeds;
    for Index := 1 to Protocol^.SpeedCount do
      Protocol^.Speeds[Index - 1] := Read(Context, Offset + 16 + (Index - 1) * 4);
    if (Protocol^.FirstPort <> 0) and (Protocol^.PortCount <> 0) then
      Inc(Table.Count);
    Offset := FindXhciExtendedCapability(Read, Context, FirstOffset, ExtendedCapabilitySupportedProtocol, Offset);
    Inc(Steps);
  end;
end;

function ProtocolOfPort(const Table: TXhciProtocolTable; Port: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Table.Count - 1 do
    if (Port >= Table.Protocols[Index].FirstPort) and
       (Port < Table.Protocols[Index].FirstPort + Table.Protocols[Index].PortCount) then
      Exit(Index);
  Result := -1;
end;

function XhciPortMajorRevision(const Table: TXhciProtocolTable; Port: LongWord): LongWord;
var
  Index: Integer;
begin
  Index := ProtocolOfPort(Table, Port);
  if Index < 0 then
    Result := 0
  else
    Result := Table.Protocols[Index].MajorRevision;
end;

{ The speed of a PSI: its bit rate is the mantissa (bits 16-31) times
  1000 to the power of its exponent (bits 4-5: b/s, kb/s, Mb/s, Gb/s),
  compared here in kb/s. }
function SpeedOfPsi(Psi: LongWord): LongWord;
var
  Mantissa: QWord;
  KilobitsPerSecond: QWord;
begin
  Mantissa := Psi shr 16;
  case (Psi shr 4) and 3 of
    0: KilobitsPerSecond := Mantissa div 1000;
    1: KilobitsPerSecond := Mantissa;
    2: KilobitsPerSecond := Mantissa * 1000;
  else
    KilobitsPerSecond := Mantissa * 1000000;
  end;
  if KilobitsPerSecond <= 1500 then
    Result := UsbSpeedLow
  else if KilobitsPerSecond <= 12000 then
    Result := UsbSpeedFull
  else if KilobitsPerSecond <= 480000 then
    Result := UsbSpeedHigh
  else if KilobitsPerSecond <= 5000000 then
    Result := UsbSpeedSuper
  else
    Result := UsbSpeedSuperPlus;
end;

function XhciPortSpeed(const Table: TXhciProtocolTable; Port, SpeedId: LongWord): LongWord;
var
  ProtocolIndex: Integer;
  Index: LongWord;
  Protocol: ^TXhciProtocol;
begin
  if SpeedId = 0 then
    Exit(0);
  ProtocolIndex := ProtocolOfPort(Table, Port);
  if ProtocolIndex >= 0 then
  begin
    Protocol := @Table.Protocols[ProtocolIndex];
    for Index := 1 to Protocol^.SpeedCount do
      if (Protocol^.Speeds[Index - 1] and $F) = SpeedId then
        Exit(SpeedOfPsi(Protocol^.Speeds[Index - 1]));
  end;
  { The default IDs. }
  case SpeedId of
    1: Result := UsbSpeedFull;
    2: Result := UsbSpeedLow;
    3: Result := UsbSpeedHigh;
    4: Result := UsbSpeedSuper;
  else
    Result := UsbSpeedSuperPlus;
  end;
end;

end.
