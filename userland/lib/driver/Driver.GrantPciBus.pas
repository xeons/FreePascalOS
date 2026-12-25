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
  A PCI function's grant (DriverBusPciFunction, protocol 1.5): the
  kernel's PCI grant calls (ControlGrantPci*, ControlGrantMapMemory,
  ControlGrantPort*, ControlGrantEnable*, ControlGrant*Dma,
  ControlGrantResetDevice) behind TPciFunctionBus. DMA buffers come as
  sections the host maps here.
}
unit Driver.GrantPciBus;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  PendingDriversAbi,
  Driver.Bus,
  Driver.GrantBus,
  Driver.PciBus;

type
  TGrantPciBus = class(TPciFunctionBus)
  private
    FGrant: TGrantBus;
  public
    constructor Create(Grant: Int64);
    destructor Destroy; override;
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    function DescribePci(out Description: TAbiGrantPciDescription): LongInt; override;
    function ReadConfig(Offset, Width: LongWord; out Value: LongWord): LongInt; override;
    function WriteConfig(Offset, Width: LongWord; Value: LongWord): LongInt; override;
    function MapBar(Index: LongWord; WriteCombining: Boolean): LongInt; override;
    function PortRead(Index: LongWord; Offset: QWord; Width: LongWord; out Value: LongWord): LongInt; override;
    function PortWrite(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord): LongInt; override;
    function EnableDevice(Flags: LongWord): LongInt; override;
    function SetBusMaster(Enabled: Boolean): LongInt; override;
    function AllocateDma(Bytes: QWord; Flags: LongWord; out Buffer: TPciDmaBuffer): LongInt; override;
    procedure FreeDma(var Buffer: TPciDmaBuffer); override;
    function ResetFunction(out Method: LongWord): LongInt; override;
    { Up to GrantPortScriptMaximum steps in one call. }
    function RunPortScript(var Script: TAbiGrantPortScript): LongInt;
  end;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Objects;

constructor TGrantPciBus.Create(Grant: Int64);
begin
  inherited Create;
  FGrant := TGrantBus.Create(Grant);
end;

destructor TGrantPciBus.Destroy;
var
  Index: LongWord;
begin
  for Index := 0 to GrantPciBarCount - 1 do
    if FMapped[Index] <> nil then
      UnmapSection(FMapped[Index]);
  FGrant.Free;
  inherited Destroy;
end;

function TGrantPciBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Result := FGrant.Describe(Description);
end;

function TGrantPciBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Result := FGrant.ReadRegister(Index, Offset, Width, Value);
end;

function TGrantPciBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := FGrant.WriteRegister(Index, Offset, Width, Value);
end;

function TGrantPciBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
begin
  Result := FGrant.ConnectInterrupt(Index, Interrupt);
end;

function TGrantPciBus.DescribePci(out Description: TAbiGrantPciDescription): LongInt;
begin
  Description := Default(TAbiGrantPciDescription);
  Description.Size := SizeOf(Description);
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantPciDescribe, @Description,
    SizeOf(Description), ControlDataIn or ControlDataOut));
end;

function TGrantPciBus.ReadConfig(Offset, Width: LongWord; out Value: LongWord): LongInt;
var
  Config: TAbiGrantPciConfig;
begin
  Config := Default(TAbiGrantPciConfig);
  Config.Size := SizeOf(Config);
  Config.Offset := Offset;
  Config.Width := Width;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantPciReadConfig, @Config, SizeOf(Config),
    ControlDataIn or ControlDataOut));
  Value := LongWord(Config.Value);
end;

function TGrantPciBus.WriteConfig(Offset, Width: LongWord; Value: LongWord): LongInt;
var
  Config: TAbiGrantPciConfig;
begin
  Config := Default(TAbiGrantPciConfig);
  Config.Size := SizeOf(Config);
  Config.Offset := Offset;
  Config.Width := Width;
  Config.Value := Value;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantPciWriteConfig, @Config, SizeOf(Config),
    ControlDataIn or ControlDataOut));
end;

function TGrantPciBus.MapBar(Index: LongWord; WriteCombining: Boolean): LongInt;
var
  Map: TAbiGrantMapMemory;
  Bytes: QWord;
begin
  if Index >= GrantPciBarCount then
    Exit(ErrorInvalidArgument);
  if FMapped[Index] <> nil then
    Exit(ErrorNone);
  Bytes := (BarBytes(Index) + 4095) and not QWord(4095);
  Map := Default(TAbiGrantMapMemory);
  Map.Size := SizeOf(Map);
  Map.Index := Index;
  Map.Offset := 0;
  Map.Length := Bytes;
  if WriteCombining then
    Map.Flags := GrantMapWriteCombining;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantMapMemory, @Map, SizeOf(Map),
    ControlDataIn or ControlDataOut));
  if Result = ErrorNone then
    FMapped[Index] := PByte(PtrUInt(Map.Address));
end;

function TGrantPciBus.PortRead(Index: LongWord; Offset: QWord; Width: LongWord; out Value: LongWord): LongInt;
var
  Access: TAbiGrantMemoryAccess;
begin
  Access := Default(TAbiGrantMemoryAccess);
  Access.Size := SizeOf(Access);
  Access.Index := Index;
  Access.Offset := Offset;
  Access.Width := Width;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantPortRead, @Access, SizeOf(Access),
    ControlDataIn or ControlDataOut));
  Value := LongWord(Access.Value);
end;

function TGrantPciBus.PortWrite(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord): LongInt;
var
  Access: TAbiGrantMemoryAccess;
begin
  Access := Default(TAbiGrantMemoryAccess);
  Access.Size := SizeOf(Access);
  Access.Index := Index;
  Access.Offset := Offset;
  Access.Width := Width;
  Access.Value := Value;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantPortWrite, @Access, SizeOf(Access),
    ControlDataIn));
end;

function TGrantPciBus.RunPortScript(var Script: TAbiGrantPortScript): LongInt;
begin
  Script.Size := SizeOf(Script);
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantPortScript, @Script, SizeOf(Script),
    ControlDataIn or ControlDataOut));
end;

function TGrantPciBus.EnableDevice(Flags: LongWord): LongInt;
var
  Enable: TAbiGrantPciEnable;
begin
  Enable.Size := SizeOf(Enable);
  Enable.Flags := Flags;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantEnableDevice, @Enable, SizeOf(Enable),
    ControlDataIn));
end;

function TGrantPciBus.SetBusMaster(Enabled: Boolean): LongInt;
var
  Enable: TAbiGrantPciEnable;
begin
  Enable.Size := SizeOf(Enable);
  Enable.Flags := 0;
  if Enabled then
    Enable.Flags := GrantEnableBusMaster;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantEnableDma, @Enable, SizeOf(Enable),
    ControlDataIn));
end;

function TGrantPciBus.AllocateDma(Bytes: QWord; Flags: LongWord; out Buffer: TPciDmaBuffer): LongInt;
var
  Request: TAbiGrantDmaBuffer;
  Handle: Int64;
  Address: Pointer;
begin
  Buffer := nil;
  Request := Default(TAbiGrantDmaBuffer);
  Request.Size := SizeOf(Request);
  Request.Flags := Flags;
  Request.Bytes := Bytes;
  Handle := KernelControlHandleWithData(FGrant.Grant, ControlGrantAllocateDma, @Request, SizeOf(Request),
    ControlDataIn or ControlDataOut);
  Result := StatusOf(Handle);
  if Result <> ErrorNone then
    Exit;
  Address := MapSection(Handle, 0, Request.Bytes);
  if Address = nil then
  begin
    CloseHandle(Handle);
    KernelControlHandleWithData(FGrant.Grant, ControlGrantFreeDma, @Request, SizeOf(Request), ControlDataIn);
    Exit(ErrorOutOfMemory);
  end;
  Buffer := TPciDmaBuffer.Create;
  Buffer.Address := Address;
  Buffer.DeviceAddress := Request.DeviceAddress;
  Buffer.Bytes := Request.Bytes;
  Buffer.Handle := Handle;
end;

procedure TGrantPciBus.FreeDma(var Buffer: TPciDmaBuffer);
var
  Request: TAbiGrantDmaBuffer;
begin
  if Buffer = nil then
    Exit;
  Request := Default(TAbiGrantDmaBuffer);
  Request.Size := SizeOf(Request);
  Request.DeviceAddress := Buffer.DeviceAddress;
  Request.Bytes := Buffer.Bytes;
  KernelControlHandleWithData(FGrant.Grant, ControlGrantFreeDma, @Request, SizeOf(Request), ControlDataIn);
  UnmapSection(Buffer.Address);
  CloseHandle(Buffer.Handle);
  FreeAndNil(Buffer);
end;

function TGrantPciBus.ResetFunction(out Method: LongWord): LongInt;
var
  Reset: TAbiGrantPciReset;
begin
  Reset.Size := SizeOf(Reset);
  Reset.Method := 0;
  Result := StatusOf(KernelControlHandleWithData(FGrant.Grant, ControlGrantResetDevice, @Reset, SizeOf(Reset),
    ControlDataIn or ControlDataOut));
  Method := Reset.Method;
end;

end.
