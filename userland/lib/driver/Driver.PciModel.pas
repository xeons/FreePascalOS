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
  A modelled PCI function for a driver's tests (U5), on the development
  host: TPciModelBus is a TPciFunctionBus whose configuration space is
  an array, whose BARs are answered by the device model (a subclass's
  ReadBar and WriteBar, called for every access: models keep their
  registers there, and act on writes), whose interrupts are counters
  the model raises (RaiseInterrupt), and whose DMA buffers are host
  memory at made-up device addresses, which the model reaches with
  DeviceMemory as the device would (an address outside every buffer is
  a DMA fault: counted, and the access dropped, as the IOMMU would).

  The kernel's checks are modelled too: configuration writes go through
  Relay.PciPolicy's table (the same unit), bus mastering off makes the
  model's DMA fault, a fence (Fence) ends every access with
  ErrorNoDevice.
}
unit Driver.PciModel;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  PendingDriversAbi,
  Relay.PciPolicy,
  Driver.Bus,
  Driver.PciBus;

const
  { Where the model's DMA buffers start for the device. }
  ModelDmaBase = QWord($10000000);

type
  TPciModelInterrupt = class(TDeviceInterrupt)
  public
    Pending: QWord;
    Acknowledged: QWord;
    Masked: Boolean;
    function Take(out Count: QWord): LongInt; override;
    function Acknowledge: LongInt; override;
  end;

  { What ConnectInterrupt gives the driver (which frees it): the bus's
    interrupt seen through it. }
  TPciModelInterruptView = class(TDeviceInterrupt)
  private
    FTarget: TPciModelInterrupt;
  public
    constructor Create(Target: TPciModelInterrupt);
    function Take(out Count: QWord): LongInt; override;
    function Acknowledge: LongInt; override;
  end;

  TPciModelBus = class(TPciFunctionBus)
  private
    FBuffers: TList;
    FNextDevice: QWord;
    FLog: TStringList;
    FInterrupts: array[0..GrantMaximumResources - 1] of TPciModelInterrupt;
  protected
    procedure Note(const Text: string);
    { The device: an access of Width bytes at Offset of BAR Index. }
    function ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord; virtual;
    procedure WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord); virtual;
    { Told of the function's reset. }
    procedure ResetModel; virtual;
  public
    Config: array[0..4095] of Byte;
    Identity: TAbiGrantPciDescription;
    Resources: array[0..GrantMaximumResources - 1] of TAbiGrantResource;
    Layout: TPciConfigLayout;
    Policy: TPciWritePolicy;
    Command: Word;
    DmaFaults: LongInt;
    Fenced: Boolean;
    RefusedWrites: LongInt;
    Resets: LongInt;
    constructor Create(VendorId, DeviceId: Word; ClassCode: LongWord);
    destructor Destroy; override;
    procedure SetBar(Index: LongWord; Kind: LongWord; Bytes: QWord; Mappable: Boolean);
    procedure SetMessageInterrupt(Kind: LongWord);
    procedure SetLineInterrupt;
    { A capability at Offset (after the last), Bytes long. }
    procedure AddCapability(Offset: LongWord; Id: Byte; Bytes: LongWord);
    procedure RaiseInterrupt(Index: LongWord);
    function InterruptOf(Index: LongWord): TPciModelInterrupt;
    { The device's DMA: Bytes at DeviceAddress, nil (and a fault) when
      no buffer of the grant holds them or bus mastering is off. }
    function DeviceMemory(DeviceAddress: QWord; Bytes: QWord): PByte;
    procedure Fence;
    function Log: TStringList;
    function BufferCount: LongInt;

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
  end;

implementation

function TPciModelInterrupt.Take(out Count: QWord): LongInt;
begin
  Count := Pending;
  Pending := 0;
  Result := ErrorNone;
end;

function TPciModelInterrupt.Acknowledge: LongInt;
begin
  Inc(Acknowledged);
  Masked := False;
  Result := ErrorNone;
end;

constructor TPciModelInterruptView.Create(Target: TPciModelInterrupt);
begin
  inherited Create;
  FTarget := Target;
  Index := Target.Index;
end;

function TPciModelInterruptView.Take(out Count: QWord): LongInt;
begin
  Result := FTarget.Take(Count);
end;

function TPciModelInterruptView.Acknowledge: LongInt;
begin
  Result := FTarget.Acknowledge;
end;

constructor TPciModelBus.Create(VendorId, DeviceId: Word; ClassCode: LongWord);
begin
  inherited Create;
  FBuffers := TList.Create;
  FLog := TStringList.Create;
  FNextDevice := ModelDmaBase;
  FillChar(Config, SizeOf(Config), 0);
  Identity := Default(TAbiGrantPciDescription);
  Identity.Size := SizeOf(Identity);
  Identity.VendorId := VendorId;
  Identity.DeviceId := DeviceId;
  Identity.ClassCode := (ClassCode shr 16) and $FF;
  Identity.Subclass := (ClassCode shr 8) and $FF;
  Identity.ProgrammingInterface := ClassCode and $FF;
  Identity.ConfigurationBytes := 256;
  Identity.DmaMode := GrantDmaTranslated;
  Identity.ResetMethods := 1 shl 2;
  Identity.Flags := GrantPciCanReset;
  PWord(@Config[0])^ := VendorId;
  PWord(@Config[2])^ := DeviceId;
  Config[$09] := ClassCode and $FF;
  Config[$0A] := (ClassCode shr 8) and $FF;
  Config[$0B] := (ClassCode shr 16) and $FF;
  Layout := Default(TPciConfigLayout);
  Layout.ConfigurationBytes := 256;
  Policy := Default(TPciWritePolicy);
  Policy.Rights := DriverPciRightDma;
end;

destructor TPciModelBus.Destroy;
var
  Index: LongInt;
  Buffer: TPciDmaBuffer;
begin
  for Index := 0 to FBuffers.Count - 1 do
  begin
    Buffer := TPciDmaBuffer(FBuffers[Index]);
    FreeMem(Buffer.Address);
    Buffer.Free;
  end;
  FBuffers.Free;
  for Index := 0 to GrantMaximumResources - 1 do
    FInterrupts[Index].Free;
  FLog.Free;
  inherited Destroy;
end;

procedure TPciModelBus.Note(const Text: string);
begin
  FLog.Add(Text);
end;

function TPciModelBus.Log: TStringList;
begin
  Result := FLog;
end;

function TPciModelBus.BufferCount: LongInt;
begin
  Result := FBuffers.Count;
end;

function TPciModelBus.ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord;
begin
  Result := 0;
end;

procedure TPciModelBus.WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord);
begin
end;

procedure TPciModelBus.ResetModel;
begin
end;

procedure TPciModelBus.SetBar(Index: LongWord; Kind: LongWord; Bytes: QWord; Mappable: Boolean);
begin
  Resources[Index].Kind := Kind;
  Resources[Index].Length := Bytes;
  Resources[Index].Flags := 0;
  if Mappable then
    Resources[Index].Flags := GrantResourceMappable;
end;

procedure TPciModelBus.SetMessageInterrupt(Kind: LongWord);
begin
  Identity.MessageKind := Kind;
  Resources[GrantPciMessageResource].Kind := GrantResourceInterrupt;
  Resources[GrantPciMessageResource].Length := 1;
end;

procedure TPciModelBus.SetLineInterrupt;
begin
  Resources[GrantPciLineResource].Kind := GrantResourceInterrupt;
  Resources[GrantPciLineResource].Flags := GrantResourceLevelTriggered;
  Resources[GrantPciLineResource].Length := 1;
end;

procedure TPciModelBus.AddCapability(Offset: LongWord; Id: Byte; Bytes: LongWord);
var
  Previous: LongWord;
begin
  Config[$06] := Config[$06] or $10;
  if Config[$34] = 0 then
    Config[$34] := Offset
  else
  begin
    Previous := Config[$34];
    while Config[Previous + 1] <> 0 do
      Previous := Config[Previous + 1];
    Config[Previous + 1] := Offset;
  end;
  Config[Offset] := Id;
  Config[Offset + 1] := 0;
  if Layout.HeaderCount <= High(Layout.Headers) then
  begin
    Layout.Headers[Layout.HeaderCount].Offset := Offset;
    Layout.Headers[Layout.HeaderCount].Bytes := 2;
    Inc(Layout.HeaderCount);
  end;
  case Id of
    $01: Layout.PowerOffset := Offset;
    $05:
      begin
        Layout.MsiOffset := Offset;
        Layout.MsiBytes := Bytes;
      end;
    $11: Layout.MsixOffset := Offset;
    $10: Layout.ExpressOffset := Offset;
    $09:
      if Layout.VendorCount <= High(Layout.Vendor) then
      begin
        Config[Offset + 2] := Bytes;
        Layout.Vendor[Layout.VendorCount].Offset := Offset + 2;
        Layout.Vendor[Layout.VendorCount].Bytes := Bytes - 2;
        Inc(Layout.VendorCount);
      end;
  end;
end;

function TPciModelBus.InterruptOf(Index: LongWord): TPciModelInterrupt;
begin
  if FInterrupts[Index] = nil then
  begin
    FInterrupts[Index] := TPciModelInterrupt.Create;
    FInterrupts[Index].Index := Index;
  end;
  Result := FInterrupts[Index];
end;

procedure TPciModelBus.RaiseInterrupt(Index: LongWord);
var
  Interrupt: TPciModelInterrupt;
begin
  Interrupt := InterruptOf(Index);
  if Interrupt.Masked then
    Exit;
  Inc(Interrupt.Pending);
  if Index = GrantPciLineResource then
    Interrupt.Masked := True;
end;

function TPciModelBus.DeviceMemory(DeviceAddress: QWord; Bytes: QWord): PByte;
var
  Index: LongInt;
  Buffer: TPciDmaBuffer;
begin
  Result := nil;
  if (Command and $0004) <> 0 then
    for Index := 0 to FBuffers.Count - 1 do
    begin
      Buffer := TPciDmaBuffer(FBuffers[Index]);
      if (DeviceAddress >= Buffer.DeviceAddress) and (DeviceAddress + Bytes <= Buffer.DeviceAddress + Buffer.Bytes) then
        Exit(Buffer.Address + (DeviceAddress - Buffer.DeviceAddress));
    end;
  Inc(DmaFaults);
  Note(Format('dma fault at %x (%d bytes)', [DeviceAddress, Bytes]));
end;

procedure TPciModelBus.Fence;
begin
  Fenced := True;
  Command := Command and not $0004;
end;

function TPciModelBus.Describe(out Description: TAbiGrantDescription): LongInt;
var
  Index: LongWord;
begin
  Description := Default(TAbiGrantDescription);
  Description.Size := SizeOf(Description);
  Description.ResourceCount := GrantMaximumResources;
  for Index := 0 to GrantMaximumResources - 1 do
    Description.Resources[Index] := Resources[Index];
  Result := ErrorNone;
end;

function TPciModelBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  if Fenced then
    Exit(ErrorNoDevice);
  if (Index >= GrantPciBarCount) or (Resources[Index].Kind <> GrantResourceMemory) or
     (Offset + Width > Resources[Index].Length) then
    Exit(ErrorInvalidArgument);
  if (Command and $0002) = 0 then
  begin
    Value := $FFFFFFFF;
    Exit(ErrorNone);
  end;
  Value := ReadBar(Index, Offset, Width);
  Result := ErrorNone;
end;

function TPciModelBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  if Fenced then
    Exit(ErrorNoDevice);
  if (Index >= GrantPciBarCount) or (Resources[Index].Kind <> GrantResourceMemory) or
     (Offset + Width > Resources[Index].Length) then
    Exit(ErrorInvalidArgument);
  if (Command and $0002) <> 0 then
    WriteBar(Index, Offset, Width, LongWord(Value));
  Result := ErrorNone;
end;

function TPciModelBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
begin
  Interrupt := nil;
  if (Index >= GrantMaximumResources) or (Resources[Index].Kind <> GrantResourceInterrupt) then
    Exit(ErrorInvalidArgument);
  { The bus keeps it: the caller's reference is a view. }
  Interrupt := TPciModelInterruptView.Create(InterruptOf(Index));
  Result := ErrorNone;
end;

function TPciModelBus.DescribePci(out Description: TAbiGrantPciDescription): LongInt;
begin
  Description := Identity;
  Result := ErrorNone;
end;

function TPciModelBus.ReadConfig(Offset, Width: LongWord; out Value: LongWord): LongInt;
begin
  Value := 0;
  if not (Width in [1, 2, 4]) or (Offset mod Width <> 0) or (Offset + Width > Identity.ConfigurationBytes) then
    Exit(ErrorInvalidArgument);
  case Width of
    1: Value := Config[Offset];
    2: Value := PWord(@Config[Offset])^;
  else
    Value := PLongWord(@Config[Offset])^;
  end;
  if Offset = $04 then
    Value := Command;
  Result := ErrorNone;
end;

function TPciModelBus.WriteConfig(Offset, Width: LongWord; Value: LongWord): LongInt;
var
  Current: LongWord;
  Written: LongWord;
  Verdict: TPciConfigVerdict;
begin
  Result := ReadConfig(Offset, Width, Current);
  if Result <> ErrorNone then
    Exit;
  Verdict := CheckPciConfigWrite(Layout, Policy, Offset, Width, Value, Current, Written);
  if not (Verdict in [PciWriteAllowed, PciWriteMasked]) then
  begin
    Inc(RefusedWrites);
    Note(Format('config write %x refused: %s', [Offset, string(PciConfigVerdictText(Verdict))]));
    Exit(ErrorAccessDenied);
  end;
  case Width of
    1: Config[Offset] := Byte(Written);
    2: PWord(@Config[Offset])^ := Word(Written);
  else
    PLongWord(@Config[Offset])^ := Written;
  end;
end;

function TPciModelBus.MapBar(Index: LongWord; WriteCombining: Boolean): LongInt;
begin
  { Every access must reach the model: nothing is mapped, the calls go
    through ReadRegister and WriteRegister. }
  if (Index >= GrantPciBarCount) or (Resources[Index].Kind <> GrantResourceMemory) then
    Exit(ErrorInvalidArgument);
  if (Resources[Index].Flags and GrantResourceMappable) = 0 then
    Exit(ErrorAccessDenied);
  Result := ErrorNone;
end;

function TPciModelBus.PortRead(Index: LongWord; Offset: QWord; Width: LongWord; out Value: LongWord): LongInt;
begin
  Value := 0;
  if Fenced then
    Exit(ErrorNoDevice);
  if (Index >= GrantPciBarCount) or (Resources[Index].Kind <> GrantResourcePorts) or
     (Offset + Width > Resources[Index].Length) then
    Exit(ErrorInvalidArgument);
  if (Policy.Rights and DriverPciRightPorts) = 0 then
    Exit(ErrorAccessDenied);
  if (Command and $0001) = 0 then
    Value := $FFFFFFFF
  else
    Value := ReadBar(Index, Offset, Width);
  Result := ErrorNone;
end;

function TPciModelBus.PortWrite(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord): LongInt;
begin
  if Fenced then
    Exit(ErrorNoDevice);
  if (Index >= GrantPciBarCount) or (Resources[Index].Kind <> GrantResourcePorts) or
     (Offset + Width > Resources[Index].Length) then
    Exit(ErrorInvalidArgument);
  if (Policy.Rights and DriverPciRightPorts) = 0 then
    Exit(ErrorAccessDenied);
  if (Command and $0001) <> 0 then
    WriteBar(Index, Offset, Width, Value);
  Result := ErrorNone;
end;

function TPciModelBus.EnableDevice(Flags: LongWord): LongInt;
begin
  if Fenced then
    Exit(ErrorNoDevice);
  Command := Command and not $0003;
  if (Flags and GrantEnableMemory) <> 0 then
    Command := Command or $0002;
  if (Flags and GrantEnablePorts) <> 0 then
  begin
    if (Policy.Rights and DriverPciRightPorts) = 0 then
      Exit(ErrorAccessDenied);
    Command := Command or $0001;
  end;
  Result := ErrorNone;
end;

function TPciModelBus.SetBusMaster(Enabled: Boolean): LongInt;
begin
  if Fenced then
    Exit(ErrorNoDevice);
  if Enabled and (Identity.DmaMode = GrantDmaNone) then
    Exit(ErrorAccessDenied);
  if Enabled then
    Command := Command or $0004
  else
    Command := Command and not $0004;
  Result := ErrorNone;
end;

function TPciModelBus.AllocateDma(Bytes: QWord; Flags: LongWord; out Buffer: TPciDmaBuffer): LongInt;
var
  Rounded: QWord;
begin
  Buffer := nil;
  if Identity.DmaMode = GrantDmaNone then
    Exit(ErrorAccessDenied);
  if (Bytes = 0) or (Bytes > GrantDmaMaximumBytes) then
    Exit(ErrorInvalidArgument);
  Rounded := (Bytes + 4095) and not QWord(4095);
  Buffer := TPciDmaBuffer.Create;
  Buffer.Address := AllocMem(Rounded);
  Buffer.Bytes := Rounded;
  Buffer.DeviceAddress := FNextDevice;
  Buffer.Handle := -1;
  { A page between buffers: running off one faults. }
  Inc(FNextDevice, Rounded + 4096);
  FBuffers.Add(Buffer);
  Result := ErrorNone;
end;

procedure TPciModelBus.FreeDma(var Buffer: TPciDmaBuffer);
begin
  if Buffer = nil then
    Exit;
  FBuffers.Remove(Buffer);
  FreeMem(Buffer.Address);
  FreeAndNil(Buffer);
end;

function TPciModelBus.ResetFunction(out Method: LongWord): LongInt;
begin
  Method := 3;
  Command := Command and not $0004;
  Inc(Resets);
  ResetModel;
  Result := ErrorNone;
end;

end.
