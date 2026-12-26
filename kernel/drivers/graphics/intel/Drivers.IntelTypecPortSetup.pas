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
  The Type-C ports of a Tiger Lake or Alder Lake-P display at bring-up
  (docs/architecture/intel-graphics.md, "Type-C ports"): each VBT
  output on a Type-C port read out by Drivers.IntelTypecPorts (mode,
  pin assignment, lanes; nothing written, so the takeover keeps what
  the firmware set up) and logged, one line a port ("port D/TC#1: dp-alt,
  pin C, 4 lanes (VBT: Type-C)").
}
unit Drivers.IntelTypecPortSetup;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelTypecPorts;

const
  MaximumIntelTypecPorts = 6;

type
  TIntelTypecReadout = record
    Count: LongInt;
    Ports: array[0..MaximumIntelTypecPorts - 1] of TIntelTcPort;
  end;

{ How many Type-C ports the platform has (intel_display_device.c's
  port masks): Tiger Lake 6, Alder Lake-P, -N and Raptor Lake-P, -U 4. }
function IntelTypecPortCount(Gpu: PIntelGpu): LongInt;
{ Reads every Type-C port the VBT has an output on, then logs them. }
procedure ReadOutIntelTypecPorts(Gpu: PIntelGpu; out Readout: TIntelTypecReadout);
procedure LogIntelTypecPorts(Gpu: PIntelGpu);

implementation

uses
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelVbt,
  Drivers.IntelPlatforms;

function ReadMmio(Context: Pointer; Address: LongWord): LongWord;
begin
  Result := IntelRead32(PIntelGpu(Context)^.Mmio, Address);
end;

procedure WriteMmio(Context: Pointer; Address, Value: LongWord);
begin
  { The readout writes nothing; a connect is the modeset's. }
end;

function IntelTypecPortCount(Gpu: PIntelGpu): LongInt;
begin
  case Gpu^.Facts.Platform of
    IntelPlatformTigerLake: Result := 6;
    IntelPlatformAlderLakeP, IntelPlatformAlderLakeN, IntelPlatformRaptorLakeP, IntelPlatformRaptorLakeU:
      Result := 4;
  else
    Result := 0;
  end;
end;

procedure ReadOutIntelTypecPorts(Gpu: PIntelGpu; out Readout: TIntelTypecReadout);
var
  Access: TIntelTcAccess;
  Index: LongInt;
  Child: PIntelVbtChild;
  TcPort: LongInt;
  Count: LongInt;
begin
  Readout.Count := 0;
  Count := IntelTypecPortCount(Gpu);
  if Count = 0 then
    Exit;
  Access.Context := Gpu;
  Access.Read := @ReadMmio;
  Access.Write := @WriteMmio;
  Access.PowerGet := nil;
  Access.PowerPut := nil;
  Access.Delay := nil;
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
  begin
    Child := @Gpu^.Vbt.Children[Index];
    TcPort := Child^.Port - IntelTcDdiPort(Gpu^.Facts.DisplayVersion, 0);
    if (TcPort < 0) or (TcPort >= Count) or (Readout.Count > High(Readout.Ports)) then
      Continue;
    IntelTcPortReadOut(@Readout.Ports[Readout.Count], Access, Gpu^.Facts.DisplayVersion, TcPort,
      IntelTcIsLegacy(Child^.IsTypeC, Child^.IsThunderbolt, Child^.IsHdmi, Child^.IsDisplayPort));
    Inc(Readout.Count);
  end;
end;

procedure LogIntelTypecPorts(Gpu: PIntelGpu);
var
  Readout: TIntelTypecReadout;
  Index: LongInt;
  Port: PIntelTcPort;
begin
  { Every register read before the message opens. }
  ReadOutIntelTypecPorts(Gpu, Readout);
  if Readout.Count = 0 then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine('Type-C ports as the firmware left them');
  for Index := 0 to Readout.Count - 1 do
  begin
    Port := @Readout.Ports[Index];
    DebugWrite('       port ');
    DebugWrite(PChar(@Port^.Name[0]));
    DebugWrite(': ');
    DebugWrite(TcModeName(Port^.Mode));
    if Port^.Mode = TcModeDpAlt then
    begin
      DebugWrite(', pin ');
      DebugWriteCharacter(TcPinAssignmentLetter(Port^.PinAssignment));
    end;
    if Port^.Mode <> TcModeDisconnected then
    begin
      DebugWrite(', ');
      DebugWriteDecimal(Port^.MaximumLanes);
      DebugWrite(' lanes');
    end;
    if Port^.LegacyPort then
      DebugWrite(' (VBT: legacy)')
    else
      DebugWrite(' (VBT: Type-C)');
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

end.
