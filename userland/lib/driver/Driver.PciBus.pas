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
  A PCI function as its driver reaches it (DriverBusPciFunction, U5):
  its configuration space, its BARs (memory: through a mapping where the
  kernel allows one, else by call; I/O: by call), its message interrupt
  and INTx line, decoding and bus mastering, DMA buffers (memory the
  driver writes through Address and the device reaches at
  DeviceAddress), its reset. The host gives a driver a TGrantPciBus
  (Driver.GrantPciBus, the kernel's grant); a test gives it a model
  (Driver.PciModel), which plays the device. The driver cannot tell
  which. Nothing here calls the kernel.

  Register access goes through Read8/16/32 and Write8/16/32 (Linux's
  ioread32/iowrite32 and readl/writel): on a mapped BAR they are plain
  loads and stores, otherwise grant calls.
}
unit Driver.PciBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus;

type
  TPciDmaBuffer = class
  public
    { Where the driver reads and writes it. }
    Address: PByte;
    { Where the device reaches it. }
    DeviceAddress: QWord;
    Bytes: QWord;
    { The bus's own (a section, a model's memory). }
    Handle: Int64;
  end;

  TPciFunctionBus = class(TDeviceBus)
  private
    FDescription: TAbiGrantDescription;
    FDescribed: Boolean;
  protected
    { BAR Index mapped (nil: by call). }
    FMapped: array[0..GrantPciBarCount - 1] of PByte;
    function EnsureDescribed: Boolean;
  public
    function DescribePci(out Description: TAbiGrantPciDescription): LongInt; virtual; abstract;
    function ReadConfig(Offset, Width: LongWord; out Value: LongWord): LongInt; virtual; abstract;
    function WriteConfig(Offset, Width: LongWord; Value: LongWord): LongInt; virtual; abstract;
    { Maps the whole of BAR Index (a memory BAR the description says is
      mappable); the register calls then use the mapping. }
    function MapBar(Index: LongWord; WriteCombining: Boolean): LongInt; virtual; abstract;
    function PortRead(Index: LongWord; Offset: QWord; Width: LongWord; out Value: LongWord): LongInt;
      virtual; abstract;
    function PortWrite(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord): LongInt;
      virtual; abstract;
    { GrantEnableMemory, GrantEnablePorts. }
    function EnableDevice(Flags: LongWord): LongInt; virtual; abstract;
    function SetBusMaster(Enabled: Boolean): LongInt; virtual; abstract;
    { Bytes rounded up to pages, zeroed; Flags GrantDma*. }
    function AllocateDma(Bytes: QWord; Flags: LongWord; out Buffer: TPciDmaBuffer): LongInt; virtual; abstract;
    procedure FreeDma(var Buffer: TPciDmaBuffer); virtual; abstract;
    function ResetFunction(out Method: LongWord): LongInt; virtual; abstract;

    { The grant's resources (cached after the first call). }
    function Resource(Index: LongWord): TAbiGrantResource;
    function BarIsMemory(Index: LongWord): Boolean;
    function BarIsPorts(Index: LongWord): Boolean;
    function BarIsMappable(Index: LongWord): Boolean;
    function BarBytes(Index: LongWord): QWord;
    { The first memory BAR that is mappable, mapped (-1: none); maps
      every mappable memory BAR the driver names. }
    function MapAllBars: LongInt;

    { Registers (memory BARs mapped or by call, I/O BARs by call); the
      reads give all ones and the writes are dropped when the device is
      gone (as a removed PCIe device reads). }
    function Read8(Index: LongWord; Offset: QWord): Byte;
    function Read16(Index: LongWord; Offset: QWord): Word;
    function ReadLong(Index: LongWord; Offset: QWord): LongWord;
    procedure Write8(Index: LongWord; Offset: QWord; Value: Byte);
    procedure Write16(Index: LongWord; Offset: QWord; Value: Word);
    procedure WriteLong(Index: LongWord; Offset: QWord; Value: LongWord);
    function ReadReg(Index: LongWord; Offset: QWord; Width: LongWord): LongWord;
    procedure WriteReg(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord);

    { Configuration helpers (0 / all ones on an error). }
    function Config8(Offset: LongWord): Byte;
    function Config16(Offset: LongWord): Word;
    function Config32(Offset: LongWord): LongWord;
    { The offset of capability Id (0: none). }
    function FindCapability(Id: Byte): LongWord;
    { The offset of extended capability Id in a PCI Express function's
      configuration space (pci_find_ext_capability; 0: none). }
    function FindExtendedCapability(Id: Word): LongWord;
  end;

function PciDmaModeName(Mode: LongWord): string;

implementation

function TPciFunctionBus.EnsureDescribed: Boolean;
begin
  if not FDescribed then
    FDescribed := Describe(FDescription) = ErrorNone;
  Result := FDescribed;
end;

function TPciFunctionBus.Resource(Index: LongWord): TAbiGrantResource;
begin
  Result := Default(TAbiGrantResource);
  if EnsureDescribed and (Index < GrantMaximumResources) then
    Result := FDescription.Resources[Index];
end;

function TPciFunctionBus.BarIsMemory(Index: LongWord): Boolean;
begin
  Result := (Index < GrantPciBarCount) and (Resource(Index).Kind = GrantResourceMemory);
end;

function TPciFunctionBus.BarIsPorts(Index: LongWord): Boolean;
begin
  Result := (Index < GrantPciBarCount) and (Resource(Index).Kind = GrantResourcePorts);
end;

function TPciFunctionBus.BarIsMappable(Index: LongWord): Boolean;
begin
  Result := BarIsMemory(Index) and ((Resource(Index).Flags and GrantResourceMappable) <> 0);
end;

function TPciFunctionBus.BarBytes(Index: LongWord): QWord;
begin
  Result := Resource(Index).Length;
end;

function TPciFunctionBus.MapAllBars: LongInt;
var
  Index: LongWord;
begin
  Result := -1;
  for Index := 0 to GrantPciBarCount - 1 do
    if BarIsMappable(Index) and (FMapped[Index] = nil) then
      if (MapBar(Index, False) = ErrorNone) and (Result < 0) then
        Result := Index;
end;

function TPciFunctionBus.ReadReg(Index: LongWord; Offset: QWord; Width: LongWord): LongWord;
var
  Value: QWord;
  Port: LongWord;
begin
  if (Index < GrantPciBarCount) and (FMapped[Index] <> nil) then
  begin
    case Width of
      1: Result := PByte(FMapped[Index] + Offset)^;
      2: Result := PWord(FMapped[Index] + Offset)^;
    else
      Result := PLongWord(FMapped[Index] + Offset)^;
    end;
    Exit;
  end;
  if BarIsPorts(Index) then
  begin
    if PortRead(Index, Offset, Width, Port) <> ErrorNone then
      Exit($FFFFFFFF);
    Exit(Port);
  end;
  if ReadRegister(Index, Offset, Width, Value) <> ErrorNone then
    Exit($FFFFFFFF);
  Result := LongWord(Value);
end;

procedure TPciFunctionBus.WriteReg(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord);
begin
  if (Index < GrantPciBarCount) and (FMapped[Index] <> nil) then
  begin
    case Width of
      1: PByte(FMapped[Index] + Offset)^ := Byte(Value);
      2: PWord(FMapped[Index] + Offset)^ := Word(Value);
    else
      PLongWord(FMapped[Index] + Offset)^ := Value;
    end;
    Exit;
  end;
  if BarIsPorts(Index) then
    PortWrite(Index, Offset, Width, Value)
  else
    WriteRegister(Index, Offset, Width, Value);
end;

function TPciFunctionBus.Read8(Index: LongWord; Offset: QWord): Byte;
begin
  Result := Byte(ReadReg(Index, Offset, 1));
end;

function TPciFunctionBus.Read16(Index: LongWord; Offset: QWord): Word;
begin
  Result := Word(ReadReg(Index, Offset, 2));
end;

function TPciFunctionBus.ReadLong(Index: LongWord; Offset: QWord): LongWord;
begin
  Result := ReadReg(Index, Offset, 4);
end;

procedure TPciFunctionBus.Write8(Index: LongWord; Offset: QWord; Value: Byte);
begin
  WriteReg(Index, Offset, 1, Value);
end;

procedure TPciFunctionBus.Write16(Index: LongWord; Offset: QWord; Value: Word);
begin
  WriteReg(Index, Offset, 2, Value);
end;

procedure TPciFunctionBus.WriteLong(Index: LongWord; Offset: QWord; Value: LongWord);
begin
  WriteReg(Index, Offset, 4, Value);
end;

function TPciFunctionBus.Config8(Offset: LongWord): Byte;
var
  Value: LongWord;
begin
  if ReadConfig(Offset, 1, Value) <> ErrorNone then
    Value := $FF;
  Result := Byte(Value);
end;

function TPciFunctionBus.Config16(Offset: LongWord): Word;
var
  Value: LongWord;
begin
  if ReadConfig(Offset, 2, Value) <> ErrorNone then
    Value := $FFFF;
  Result := Word(Value);
end;

function TPciFunctionBus.Config32(Offset: LongWord): LongWord;
var
  Value: LongWord;
begin
  if ReadConfig(Offset, 4, Value) <> ErrorNone then
    Value := $FFFFFFFF;
  Result := Value;
end;

function TPciFunctionBus.FindExtendedCapability(Id: Word): LongWord;
var
  Offset: LongWord;
  Header: LongWord;
  Steps: LongInt;
begin
  Result := 0;
  Offset := $100;
  Steps := 0;
  { At most (4096 - 256) / 8 capabilities (PCI_CFG_SPACE_EXP_SIZE). }
  while (Offset >= $100) and (Offset < $1000) and (Steps < 480) do
  begin
    Header := Config32(Offset);
    if (Header = 0) or (Header = $FFFFFFFF) then
      Exit;
    if (Header and $FFFF) = Id then
      Exit(Offset);
    Offset := (Header shr 20) and $FFC;
    Inc(Steps);
  end;
end;

function TPciFunctionBus.FindCapability(Id: Byte): LongWord;
var
  Offset: LongWord;
  Steps: LongInt;
begin
  Result := 0;
  if (Config16($06) and $0010) = 0 then
    Exit;
  Offset := Config8($34) and $FC;
  Steps := 0;
  while (Offset >= $40) and (Offset < $100) and (Steps < 48) do
  begin
    if Config8(Offset) = Id then
      Exit(Offset);
    Offset := Config8(Offset + 1) and $FC;
    Inc(Steps);
  end;
end;

function PciDmaModeName(Mode: LongWord): string;
begin
  case Mode of
    GrantDmaTranslated: Result := 'translated';
    GrantDmaUnconfined: Result := 'unconfined';
  else
    Result := 'none';
  end;
end;

end.
