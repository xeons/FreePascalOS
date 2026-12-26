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
  The U5 user-mode PCI drivers' pure parts on the host
  (docs/architecture/driver-framework-user-mode-u5.md): the PCI
  configuration write policy (Relay.PciPolicy), the manifests' PCI keys,
  the modelled function's DMA and fencing (Driver.PciModel), the virtio
  PCI transport with virtio-rng and virtio-input on modelled devices,
  and rtl8139test's loopback, bad DMA and unacknowledged interrupt on a
  modelled RTL8139.
}
program PciDriverReplayTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  TestChecks,
  Driver.Objects,
  Driver.Bus,
  Driver.PciBus,
  Driver.PciModel,
  Driver.VirtioPci,
  Driver.Manifest,
  Relay.PciPolicy,
  VirtioRng.Driver,
  VirtioInput.Driver,
  Rtl8139Test.Driver,
  PendingDriversAbi,
  UsbDriverHarness;

{ --- The configuration write policy -------------------------------------------- }

function Verdict(const Model: TPciModelBus; constref Policy: TPciWritePolicy; Offset, Width, Value,
  Current: LongWord; out Written: LongWord): TPciConfigVerdict;
begin
  Result := CheckPciConfigWrite(Model.Layout, Policy, Offset, Width, Value, Current, Written);
end;

procedure TestPolicy;
var
  Model: TPciModelBus;
  Policy: TPciWritePolicy;
  Written: LongWord;
  Entry: TAbiDriverServicePciPolicy;
begin
  Model := TPciModelBus.Create($10EC, $5260, $FF0000);
  try
    Model.Layout.ConfigurationBytes := 4096;
    Model.AddCapability($40, $01, 8);
    Model.AddCapability($50, $05, 24);
    Model.AddCapability($70, $11, 12);
    Model.AddCapability($80, $10, 60);
    Model.AddCapability($C0, $09, 16);
    Policy := Default(TPciWritePolicy);
    Check(Verdict(Model, Policy, $04, 2, $0006, 0, Written) = PciWriteCommand, 'policy: the command register is the kernel''s');
    Check(Verdict(Model, Policy, $10, 4, $FFFFFFFF, 0, Written) = PciWriteReadOnly, 'policy: a BAR is read-only');
    Check(Verdict(Model, Policy, $3C, 1, 5, 0, Written) = PciWriteReadOnly, 'policy: the interrupt line is read-only');
    Check(Verdict(Model, Policy, $44, 2, 3, 0, Written) = PciWritePower, 'policy: power management is the kernel''s');
    Check(Verdict(Model, Policy, $52, 2, 1, 0, Written) = PciWriteMessages, 'policy: MSI control is the kernel''s');
    Check(Verdict(Model, Policy, $72, 2, $8000, 0, Written) = PciWriteMessages, 'policy: MSI-X control is the kernel''s');
    Check(Verdict(Model, Policy, $C0, 1, 9, 0, Written) = PciWriteReadOnly, 'policy: a capability''s header is read-only');
    Check(Verdict(Model, Policy, $C4, 4, $12345678, 0, Written) = PciWriteAllowed, 'policy: a vendor capability''s body is the driver''s');
    Check(Verdict(Model, Policy, $80 + PciExpressDeviceControl, 2, $2000, 0, Written) = PciWriteExpress,
      'policy: PCIe device control is the kernel''s');
    Check(Verdict(Model, Policy, $80 + PciExpressLinkControl, 2, $0003, $0040, Written) = PciWriteExpress,
      'policy: ASPM refused without the right');
    Policy.Rights := DriverPciRightAspm;
    Check((Verdict(Model, Policy, $80 + PciExpressLinkControl, 2, $FFFF, $0040, Written) = PciWriteMasked) and
      (Written = $0143), 'policy: with the right only ASPM and clock request change ($0040 kept, $0103 taken)');
    Check(Verdict(Model, Policy, $80 + PciExpressDeviceControl2, 2, $0400, 0, Written) = PciWriteExpress,
      'policy: LTR refused without its right');
    Policy.Rights := DriverPciRightLtr;
    Check((Verdict(Model, Policy, $80 + PciExpressDeviceControl2, 2, $FFFF, $0010, Written) = PciWriteMasked) and
      (Written = $0410), 'policy: with the right only LTR enable changes');
    Check(Verdict(Model, Policy, $E0, 4, 1, 0, Written) = PciWriteNotListed, 'policy: a register not listed is refused');
    Entry := Default(TAbiDriverServicePciPolicy);
    Entry.Rights := DriverPciRightPorts or $100;
    Entry.RangeCount := 2;
    Entry.Ranges[0].First := $E0;
    Entry.Ranges[0].Last := $EF;
    Entry.Ranges[1].First := $10;
    Entry.Ranges[1].Last := $13;
    LoadPciWritePolicy(Policy, Entry);
    Check(Policy.Rights = DriverPciRightPorts, 'policy: unknown rights dropped');
    Check(Policy.RangeCount = 1, 'policy: a range below 40h dropped');
    Check(Verdict(Model, Policy, $E4, 4, 1, 0, Written) = PciWriteAllowed, 'policy: a listed range is the driver''s');
    Check(Verdict(Model, Policy, $EE, 4, 1, 0, Written) <> PciWriteAllowed, 'policy: a write running past the range is not');
    Check(Verdict(Model, Policy, $E1, 2, 1, 0, Written) = PciWriteBadAccess, 'policy: an unaligned access is refused');
    Check(Verdict(Model, Policy, $1000, 4, 1, 0, Written) = PciWriteBadAccess, 'policy: past the configuration space');
  finally
    Model.Free;
  end;
end;

{ --- Manifests ---------------------------------------------------------------- }

procedure TestManifests;
var
  Manifest: TDriverManifest;
  Policy: TAbiDriverServicePciPolicy;
  Raised: Boolean;
begin
  Manifest := LoadDriverManifest('userland/lib/drivers/virtio-rng/driver.toml');
  Check(ManifestIsPci(Manifest), 'manifest: virtio-rng is a PCI driver');
  Check((Length(Manifest.Matches) = 2) and (Manifest.Matches[0].Bus = DeviceBusPci) and
    (Manifest.Matches[0].Vendor = $1AF4) and (Manifest.Matches[0].Product = $1044) and
    (Manifest.Matches[1].Product = $1005), 'manifest: virtio-rng''s modern and transitional ids');
  Check((Length(Manifest.Modes) = 2) and (Manifest.Modes[0] = 'kernel'), 'manifest: virtio-rng is dual mode, kernel first');
  Check((Length(Manifest.Publishes) = 1) and (Manifest.Publishes[0] = DriverClassRandom), 'manifest: the random class');
  Policy := ManifestToPciPolicy(Manifest);
  Check(Policy.Rights = DriverPciRightDma, 'manifest: virtio-rng asks for DMA only');
  Manifest := LoadDriverManifest('userland/lib/drivers/virtio-input/driver.toml');
  Check((Manifest.Publishes[0] = DriverClassInput) and (Manifest.Matches[0].Product = $1052),
    'manifest: virtio-input, the input class');
  Manifest := LoadDriverManifest('userland/lib/drivers/rtl8139test/driver.toml');
  Check(Manifest.IsTest and (ManifestToPciPolicy(Manifest).Rights = DriverPciRightDma or DriverPciRightPorts),
    'manifest: rtl8139test, a test driver with DMA and ports');
  Manifest := ParseDriverManifest('name = "x"'#10'version = "1"'#10'mode = ["user"]'#10'protocol = "1.5"'#10 +
    '[[match]]'#10'bus = "pci"'#10'pci-class = "0C0330/FFFFFF"'#10 +
    '[grant]'#10'kind = "pci-function"'#10'aspm = true'#10'config-write = ["0x40-0x4F", "0xA0-0xA3"]'#10);
  Policy := ManifestToPciPolicy(Manifest);
  Check((Manifest.Matches[0].DeviceClass = $0C0330) and (Manifest.Matches[0].DeviceSubclass = $FFFFFF),
    'manifest: a class match (class code and mask)');
  Check((Policy.Rights = DriverPciRightAspm) and (Policy.RangeCount = 2) and (Policy.Ranges[1].First = $A0) and
    (Policy.Ranges[1].Last = $A3), 'manifest: the ASPM right and two config-write ranges');
  Raised := False;
  try
    ParseDriverManifest('name = "x"'#10'version = "1"'#10'mode = ["user"]'#10'[[match]]'#10'bus = "pci"'#10 +
      'id = ["usb:v1234"]'#10);
  except
    on EManifest do
      Raised := True;
  end;
  Check(Raised, 'manifest: a USB id in a PCI match is refused');
end;

{ --- A modelled virtio device ---------------------------------------------------- }

const
  VirtioBar = 4;
  CommonAt = $0000;
  IsrAt = $1000;
  DeviceAt = $2000;
  NotifyAt = $3000;
  NotifyMultiplier = 4;
  ModelQueueSize = 64;

type
  TModelQueue = record
    Size: Word;
    Vector: Word;
    Enabled: Word;
    Descriptors: QWord;
    Available: QWord;
    Used: QWord;
    LastAvailable: Word;
    UsedIndex: Word;
  end;

  TVirtioModel = class(TPciModelBus)
  protected
    function ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord; override;
    procedure WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord); override;
    function ReadDevice(Offset: LongWord): Byte; virtual;
    procedure WriteDevice(Offset: LongWord; Value: Byte); virtual;
    { A buffer the device fills: Bytes it wrote. }
    function Serve(Queue: LongWord; Buffer: PByte; Bytes: LongWord): LongWord; virtual;
  public
    Features: QWord;
    DriverFeatures: QWord;
    FeatureSelect: LongWord;
    DriverFeatureSelect: LongWord;
    Status: Byte;
    ConfigVector: Word;
    QueueSelect: Word;
    Queues: array[0..1] of TModelQueue;
    Isr: Byte;
    Notified: LongInt;
    { Hold buffers instead of serving them at the notification. }
    Holding: Boolean;
    constructor Create(DeviceId: Word; ClassCode: LongWord);
    procedure AddVirtioCapability(Offset: LongWord; Kind: Byte; At, Length: LongWord);
    { Serves what the driver made available on Queue; True if it used one. }
    function Process(Queue: LongWord): Boolean;
  end;

constructor TVirtioModel.Create(DeviceId: Word; ClassCode: LongWord);
begin
  inherited Create($1AF4, DeviceId, ClassCode);
  SetBar(VirtioBar, GrantResourceMemory, $4000, True);
  SetMessageInterrupt(GrantPciMessageMsix);
  AddVirtioCapability($40, VirtioCapabilityCommon, CommonAt, $38);
  AddVirtioCapability($54, VirtioCapabilityIsr, IsrAt, 4);
  AddVirtioCapability($68, VirtioCapabilityDevice, DeviceAt, $100);
  AddVirtioCapability($7C, VirtioCapabilityNotify, NotifyAt, $100);
  PLongWord(@Config[$7C + 16])^ := NotifyMultiplier;
  Features := (QWord(1) shl VirtioFeatureVersion1) or (QWord(1) shl VirtioFeatureAccessPlatform) or
    (QWord(1) shl VirtioFeatureRingPacked);
  Queues[0].Size := ModelQueueSize;
  Queues[1].Size := ModelQueueSize;
end;

procedure TVirtioModel.AddVirtioCapability(Offset: LongWord; Kind: Byte; At, Length: LongWord);
var
  Bytes: LongWord;
begin
  Bytes := 16;
  if Kind = VirtioCapabilityNotify then
    Bytes := 20;
  AddCapability(Offset, $09, Bytes);
  Config[Offset + 3] := Kind;
  Config[Offset + 4] := VirtioBar;
  PLongWord(@Config[Offset + 8])^ := At;
  PLongWord(@Config[Offset + 12])^ := Length;
end;

function TVirtioModel.ReadDevice(Offset: LongWord): Byte;
begin
  Result := 0;
end;

procedure TVirtioModel.WriteDevice(Offset: LongWord; Value: Byte);
begin
end;

function TVirtioModel.Serve(Queue: LongWord; Buffer: PByte; Bytes: LongWord): LongWord;
begin
  Result := 0;
end;

function TVirtioModel.ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord;
var
  Queue: ^TModelQueue;
  Value: QWord;
  Shift: LongInt;
begin
  Result := 0;
  if (Offset >= DeviceAt) and (Offset < DeviceAt + $100) then
  begin
    for Shift := 0 to LongInt(Width) - 1 do
      Result := Result or (LongWord(ReadDevice(Offset - DeviceAt + LongWord(Shift))) shl (8 * Shift));
    Exit;
  end;
  if Offset = IsrAt then
  begin
    Result := Isr;
    Isr := 0;
    Exit;
  end;
  Queue := @Queues[QueueSelect mod 2];
  case Offset of
    VirtioCommonDeviceFeature:
      if FeatureSelect = 0 then
        Result := LongWord(Features)
      else if FeatureSelect = 1 then
        Result := LongWord(Features shr 32);
    VirtioCommonConfigVector: Result := ConfigVector;
    VirtioCommonQueueCount: Result := 2;
    VirtioCommonStatus: Result := Status;
    VirtioCommonConfigGeneration: Result := 0;
    VirtioCommonQueueSelect: Result := QueueSelect;
    VirtioCommonQueueSize: Result := Queue^.Size;
    VirtioCommonQueueVector: Result := Queue^.Vector;
    VirtioCommonQueueEnable: Result := Queue^.Enabled;
    VirtioCommonQueueNotifyOffset: Result := QueueSelect;
  else
    Value := 0;
    Result := LongWord(Value);
  end;
end;

procedure TVirtioModel.WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord);
var
  Queue: ^TModelQueue;
begin
  if (Offset >= DeviceAt) and (Offset < DeviceAt + $100) then
  begin
    WriteDevice(Offset - DeviceAt, Byte(Value));
    Exit;
  end;
  if (Offset >= NotifyAt) and (Offset < NotifyAt + $100) then
  begin
    Inc(Notified);
    if not Holding then
      while Process(Value) do ;
    Exit;
  end;
  Queue := @Queues[QueueSelect mod 2];
  case Offset of
    VirtioCommonDeviceFeatureSelect: FeatureSelect := Value;
    VirtioCommonDriverFeatureSelect: DriverFeatureSelect := Value;
    VirtioCommonDriverFeature:
      if DriverFeatureSelect = 0 then
        DriverFeatures := (DriverFeatures and $FFFFFFFF00000000) or Value
      else
        DriverFeatures := (DriverFeatures and $FFFFFFFF) or (QWord(Value) shl 32);
    VirtioCommonConfigVector: ConfigVector := Value;
    VirtioCommonStatus:
      begin
        Status := Value;
        { FEATURES_OK only for features offered. }
        if ((Value and VirtioStatusFeaturesOk) <> 0) and ((DriverFeatures and not Features) <> 0) then
          Status := Status and not VirtioStatusFeaturesOk;
        if Value = 0 then
        begin
          Queues[0].Enabled := 0;
          Queues[1].Enabled := 0;
          Queues[0].LastAvailable := 0;
          Queues[1].LastAvailable := 0;
          Queues[0].UsedIndex := 0;
          Queues[1].UsedIndex := 0;
          Queues[0].Size := ModelQueueSize;
          Queues[1].Size := ModelQueueSize;
        end;
      end;
    VirtioCommonQueueSelect: QueueSelect := Value;
    VirtioCommonQueueSize: Queue^.Size := Value;
    VirtioCommonQueueVector: Queue^.Vector := Value;
    VirtioCommonQueueEnable: Queue^.Enabled := Value;
    VirtioCommonQueueDescriptorLow: Queue^.Descriptors := (Queue^.Descriptors and $FFFFFFFF00000000) or Value;
    VirtioCommonQueueDescriptorHigh: Queue^.Descriptors := (Queue^.Descriptors and $FFFFFFFF) or (QWord(Value) shl 32);
    VirtioCommonQueueAvailableLow: Queue^.Available := (Queue^.Available and $FFFFFFFF00000000) or Value;
    VirtioCommonQueueAvailableHigh: Queue^.Available := (Queue^.Available and $FFFFFFFF) or (QWord(Value) shl 32);
    VirtioCommonQueueUsedLow: Queue^.Used := (Queue^.Used and $FFFFFFFF00000000) or Value;
    VirtioCommonQueueUsedHigh: Queue^.Used := (Queue^.Used and $FFFFFFFF) or (QWord(Value) shl 32);
  end;
end;

function TVirtioModel.Process(Queue: LongWord): Boolean;
var
  Q: ^TModelQueue;
  Available: PByte;
  Used: PByte;
  Head: Word;
  Descriptor: PByte;
  Buffer: PByte;
  Written: LongWord;
begin
  Result := False;
  if Queue > 1 then
    Exit;
  Q := @Queues[Queue];
  if (Q^.Enabled = 0) or ((Status and VirtioStatusDriverOk) = 0) then
    Exit;
  Available := DeviceMemory(Q^.Available, 4 + 2 * QWord(Q^.Size));
  Used := DeviceMemory(Q^.Used, 4 + 8 * QWord(Q^.Size));
  if (Available = nil) or (Used = nil) then
    Exit;
  if PWord(Available + 2)^ = Q^.LastAvailable then
    Exit;
  Head := PWord(Available + 4 + 2 * (Q^.LastAvailable mod Q^.Size))^;
  Inc(Q^.LastAvailable);
  Descriptor := DeviceMemory(Q^.Descriptors + 16 * QWord(Head), 16);
  if Descriptor = nil then
    Exit;
  Buffer := DeviceMemory(PQWord(Descriptor)^, PLongWord(Descriptor + 8)^);
  if Buffer = nil then
    Exit;
  Written := Serve(Queue, Buffer, PLongWord(Descriptor + 8)^);
  PLongWord(Used + 4 + 8 * (Q^.UsedIndex mod Q^.Size))^ := Head;
  PLongWord(Used + 8 + 8 * (Q^.UsedIndex mod Q^.Size))^ := Written;
  Inc(Q^.UsedIndex);
  PWord(Used + 2)^ := Q^.UsedIndex;
  Isr := Isr or VirtioIsrQueue;
  RaiseInterrupt(GrantPciMessageResource);
  Result := True;
end;

{ --- virtio-rng on the model ------------------------------------------------------ }

type
  TRngModel = class(TVirtioModel)
  protected
    function Serve(Queue: LongWord; Buffer: PByte; Bytes: LongWord): LongWord; override;
  public
    Served: LongWord;
  end;

function TRngModel.Serve(Queue: LongWord; Buffer: PByte; Bytes: LongWord): LongWord;
var
  Index: LongInt;
begin
  { Half of what was asked at most, as a device may. }
  Result := (Bytes + 1) div 2;
  for Index := 0 to LongInt(Result) - 1 do
    Buffer[Index] := Byte(Served + LongWord(Index) + 1);
  Inc(Served, Result);
end;

procedure Fire(Driver: TDriver; Model: TPciModelBus);
var
  Interrupt: TDeviceInterrupt;
begin
  Interrupt := Driver.InterruptAt(0);
  if Interrupt <> nil then
    Driver.InterruptFired(Interrupt, 1);
end;

procedure TestVirtioRng;
var
  Model: TRngModel;
  Driver: TVirtioRngDriver;
  Completer: TListCompleter;
  Classes: TClassDeviceList;
  First, Second, Third: TTestRequest;
  Done: TCompletion;
  Faults: LongInt;
begin
  Model := TRngModel.Create($1044, $FF0000);
  Model.Policy.Rights := DriverPciRightDma;
  Completer := TListCompleter.Create;
  Driver := TVirtioRngDriver.Create;
  Driver.Completer := Completer;
  try
    Check(Driver.AddDevice(Model, 'pci:0000:00:03.0', 1, nil) = ErrorNone, 'virtio-rng: added on the PCI function');
    Check(Driver.StartDevice(Classes) = ErrorNone, 'virtio-rng: starts');
    Check((Classes.Count = 1) and (Classes.Classes[0] = DriverClassRandom), 'virtio-rng: the random class');
    Check((Model.Status and (VirtioStatusDriverOk or VirtioStatusFeaturesOk)) = VirtioStatusDriverOk or
      VirtioStatusFeaturesOk, 'virtio-rng: DRIVER_OK after FEATURES_OK');
    Check((Model.DriverFeatures and (QWord(1) shl VirtioFeatureAccessPlatform)) <> 0,
      'virtio-rng: ACCESS_PLATFORM taken (the device translates through the IOMMU)');
    Check((Model.DriverFeatures and (QWord(1) shl VirtioFeatureRingPacked)) = 0, 'virtio-rng: no packed ring');
    Check((Model.Queues[0].Enabled = 1) and (Model.Queues[0].Vector = 0) and (Model.ConfigVector = 0),
      'virtio-rng: its queue on MSI-X vector 0');
    Check((Model.Command and $0006) = $0006, 'virtio-rng: memory decoding and bus mastering on');
    First := TTestRequest.Create(1, DriverRequestRead, DriverControlRandomFill, 0, 64);
    Second := TTestRequest.Create(2, DriverRequestRead, DriverControlRandomFill, 0, 16);
    Third := TTestRequest.Create(3, DriverRequestRead, DriverControlRandomFill, 0, 16);
    Driver.StartRequest(First.Request);
    Driver.StartRequest(Second.Request);
    Driver.StartRequest(Third.Request);
    Check(Model.Notified = 1, 'virtio-rng: one buffer at a time, as virtio_read (data_avail)');
    Fire(Driver, Model);
    Check(Completer.Find(1, Done) and (Done.Status = ErrorNone) and (Done.Value = 32),
      'virtio-rng: the first read answered with the 32 bytes the device wrote');
    Check((First.Buffer[0] = 1) and (First.Buffer[31] = 32), 'virtio-rng: the device''s bytes');
    Fire(Driver, Model);
    Driver.Cancel(3);
    Check(Completer.Find(2, Done) and (Done.Value = 8), 'virtio-rng: the next read after it');
    Fire(Driver, Model);
    Check(Completer.Find(3, Done) and (Done.Status = ErrorCanceled), 'virtio-rng: a read cancelled in flight');
    Faults := Model.DmaFaults;
    Check(Model.DeviceMemory(ModelDmaBase + $100000, 16) = nil, 'model: a device address no buffer holds');
    Check(Model.DmaFaults = Faults + 1, 'model: counted as a DMA fault');
    Model.Fence;
    Check(Model.DeviceMemory(ModelDmaBase, 16) = nil, 'model: nothing reached once fenced');
    First.Free;
    Second.Free;
    Third.Free;
  finally
    Driver.Free;
    Completer.Free;
    Model.Free;
  end;
end;

{ --- virtio-input on the model ------------------------------------------------------ }

type
  TInputModel = class(TVirtioModel)
  protected
    function ReadDevice(Offset: LongWord): Byte; override;
    procedure WriteDevice(Offset: LongWord; Value: Byte); override;
    function Serve(Queue: LongWord; Buffer: PByte; Bytes: LongWord): LongWord; override;
  public
    Select: Byte;
    Subselect: Byte;
    { QEMU's virtio keyboard (keys, EV_LED's Num, Caps and Scroll Lock)
      instead of its tablet. }
    Keyboard: Boolean;
    { The status queue's events as read: type, code, value. }
    StatusEvents: array of array[0..2] of LongInt;
    Pending: array of array[0..3] of Word;
    { The event in the next buffer of the event queue. }
    procedure Send(Kind, Code: Word; Value: LongInt);
  end;

function KeyboardConfig(Select, Subselect: Byte; out Bytes: TBytes): Byte;
const
  Name = 'QEMU Virtio Keyboard';
begin
  Bytes := nil;
  case Select of
    VirtioInputConfigIdName:
      begin
        SetLength(Bytes, Length(Name));
        Move(Name[1], Bytes[0], Length(Name));
      end;
    VirtioInputConfigEventBits:
      case Subselect of
        EventKey:
          begin
            { KEY_ESC to KEY_KPDOT. }
            SetLength(Bytes, 11);
            FillChar(Bytes[0], 11, $FF);
            Bytes[0] := $FE;
          end;
        { EV_LED: LED_NUML, LED_CAPSL, LED_SCROLLL, LED_COMPOSE,
          LED_KANA (QEMU's virtio-input-hid). }
        $11:
          begin
            SetLength(Bytes, 1);
            Bytes[0] := $1F;
          end;
      end;
  end;
  Result := Length(Bytes);
end;

function InputConfig(Select, Subselect: Byte; out Bytes: TBytes): Byte;
const
  Name = 'QEMU Virtio Tablet';
begin
  Bytes := nil;
  case Select of
    VirtioInputConfigIdName:
      begin
        SetLength(Bytes, Length(Name));
        Move(Name[1], Bytes[0], Length(Name));
      end;
    VirtioInputConfigEventBits:
      case Subselect of
        EventKey:
          begin
            SetLength(Bytes, 42);
            FillChar(Bytes[0], 42, 0);
            Bytes[$110 div 8] := $07;
          end;
        EventAbsolute:
          begin
            SetLength(Bytes, 1);
            Bytes[0] := $03;
          end;
        EventRelative:
          begin
            SetLength(Bytes, 2);
            Bytes[0] := 0;
            Bytes[1] := $01;
          end;
      end;
    VirtioInputConfigAbsoluteInfo:
      if Subselect <= 1 then
      begin
        SetLength(Bytes, 20);
        FillChar(Bytes[0], 20, 0);
        PLongInt(@Bytes[4])^ := 32767;
      end;
  end;
  Result := Length(Bytes);
end;

function TInputModel.Serve(Queue: LongWord; Buffer: PByte; Bytes: LongWord): LongWord;
begin
  Result := 0;
  if (Queue = 1) and (Bytes >= 8) then
  begin
    SetLength(StatusEvents, Length(StatusEvents) + 1);
    StatusEvents[High(StatusEvents)][0] := PWord(Buffer)^;
    StatusEvents[High(StatusEvents)][1] := PWord(Buffer + 2)^;
    StatusEvents[High(StatusEvents)][2] := PLongInt(Buffer + 4)^;
  end;
end;

function TInputModel.ReadDevice(Offset: LongWord): Byte;
var
  Bytes: TBytes;
  Size: Byte;
begin
  if Keyboard then
    Size := KeyboardConfig(Select, Subselect, Bytes)
  else
    Size := InputConfig(Select, Subselect, Bytes);
  case Offset of
    0: Result := Select;
    1: Result := Subselect;
    2: Result := Size;
  else
    if (Offset >= 8) and (Offset - 8 < Size) then
      Result := Bytes[Offset - 8]
    else
      Result := 0;
  end;
end;

procedure TInputModel.WriteDevice(Offset: LongWord; Value: Byte);
begin
  case Offset of
    0: Select := Value;
    1: Subselect := Value;
  end;
end;

procedure TInputModel.Send(Kind, Code: Word; Value: LongInt);
var
  Q: ^TModelQueue;
  Available, Used, Descriptor, Buffer: PByte;
  Head: Word;
begin
  Q := @Queues[0];
  Available := DeviceMemory(Q^.Available, 4 + 2 * QWord(Q^.Size));
  Used := DeviceMemory(Q^.Used, 4 + 8 * QWord(Q^.Size));
  if (Available = nil) or (Used = nil) or (PWord(Available + 2)^ = Q^.LastAvailable) then
    Exit;
  Head := PWord(Available + 4 + 2 * (Q^.LastAvailable mod Q^.Size))^;
  Inc(Q^.LastAvailable);
  Descriptor := DeviceMemory(Q^.Descriptors + 16 * QWord(Head), 16);
  Buffer := DeviceMemory(PQWord(Descriptor)^, 8);
  if Buffer = nil then
    Exit;
  PWord(Buffer)^ := Kind;
  PWord(Buffer + 2)^ := Code;
  PLongInt(Buffer + 4)^ := Value;
  PLongWord(Used + 4 + 8 * (Q^.UsedIndex mod Q^.Size))^ := Head;
  PLongWord(Used + 8 + 8 * (Q^.UsedIndex mod Q^.Size))^ := 8;
  Inc(Q^.UsedIndex);
  PWord(Used + 2)^ := Q^.UsedIndex;
  RaiseInterrupt(GrantPciMessageResource);
end;

procedure TestVirtioInput;
var
  Model: TInputModel;
  Driver: TVirtioInputDriver;
  Completer: TListCompleter;
  Classes: TClassDeviceList;
  Read1, Read2: TTestRequest;
  Done: TCompletion;
  Report: TAbiDriverInputReport;
  Index: LongInt;
begin
  Model := TInputModel.Create($1052, $098000);
  Model.Holding := True;
  Model.Policy.Rights := DriverPciRightDma;
  Completer := TListCompleter.Create;
  Driver := TVirtioInputDriver.Create;
  Driver.Completer := Completer;
  try
    Driver.AddDevice(Model, 'pci:0000:00:04.0', 1, nil);
    Check(Driver.StartDevice(Classes) = ErrorNone, 'virtio-input: starts');
    Check((Classes.Count = 1) and (Classes.Classes[0] = DriverClassInput), 'virtio-input: the input class');
    Check(Model.Queues[0].Enabled = 1, 'virtio-input: its event queue enabled');
    Check(Model.Notified = 1, 'virtio-input: the event buffers given at once (virtinput_fill_evt)');
    Read1 := TTestRequest.Create(1, DriverRequestRead, DriverControlInputEvent, 0, SizeOf(TAbiDriverInputReport));
    Driver.StartRequest(Read1.Request);
    Check(Completer.Find(1, Done) and (Done.Value = SizeOf(TAbiDriverInputReport)), 'virtio-input: the first read answered');
    Move(Read1.Buffer[0], Report, SizeOf(Report));
    Check(Report.Kind = DriverInputPublished, 'virtio-input: with what the device has');
    Check(StrPas(@Report.Name[0]) = 'QEMU Virtio Tablet', 'virtio-input: its name (VIRTIO_INPUT_CFG_ID_NAME)');
    Check(Report.Capabilities = DriverInputAbsolute or DriverInputButtons or DriverInputWheel,
      'virtio-input: absolute axes, buttons and a wheel, no keys ($' + IntToHex(Report.Capabilities, 2) + ')');
    Check((Report.AxisX.Minimum = 0) and (Report.AxisX.Maximum = 32767) and (Report.AxisY.Maximum = 32767),
      'virtio-input: the ABS_X and ABS_Y ranges');
    Read2 := TTestRequest.Create(2, DriverRequestRead, DriverControlInputEvent, 0, SizeOf(TAbiDriverInputReport));
    Driver.StartRequest(Read2.Request);
    Check(not Completer.Find(2, Done), 'virtio-input: a read waits for a frame');
    Model.Send(EventAbsolute, 0, 1000);
    Model.Send(EventAbsolute, 1, 2000);
    Model.Send(EventKey, $110, 1);
    Fire(Driver, Model);
    Check(not Completer.Find(2, Done), 'virtio-input: nothing before EV_SYN');
    Model.Send(EventSync, 0, 0);
    Fire(Driver, Model);
    Check(Completer.Find(2, Done), 'virtio-input: the frame goes at SYN_REPORT');
    Move(Read2.Buffer[0], Report, SizeOf(Report));
    Check((Report.Kind = DriverInputEvents) and (Report.Count = 3) and (Report.Events[0].Kind = DriverInputEventAbsolute) and
      (Report.Events[1].Value = 2000) and (Report.Events[2].Code = $110), 'virtio-input: its three events in order');
    for Index := 1 to 70 do
    begin
      Model.Send(EventRelative, 8, 1);
      Model.Send(EventSync, 0, 0);
      Fire(Driver, Model);
    end;
    Check(Model.DmaFaults = 0, 'virtio-input: its buffers given back as they are read (no fault over 140 events)');
    Read1.Free;
    Read2.Free;
  finally
    Driver.Free;
    Completer.Free;
    Model.Free;
  end;
end;

function StatusIs(Model: TInputModel; Index: LongInt; Code, Value: LongInt): Boolean;
begin
  Result := (Index < Length(Model.StatusEvents)) and (Model.StatusEvents[Index][0] = $11) and
    (Model.StatusEvents[Index][1] = Code) and (Model.StatusEvents[Index][2] = Value);
end;

procedure TestVirtioInputLights;
var
  Model: TInputModel;
  Driver: TVirtioInputDriver;
  Completer: TListCompleter;
  Classes: TClassDeviceList;
  Read: TTestRequest;
  Lights: TTestRequest;
  Done: TCompletion;
  Report: TAbiDriverInputReport;
  Index: LongInt;
  NextId: QWord;

  function SetLights(Value: LongWord): Boolean;
  begin
    Inc(NextId);
    Lights := TTestRequest.Create(NextId, DriverRequestControl, DriverControlInputLights, Value, 0);
    Driver.StartRequest(Lights.Request);
    Result := Completer.Find(NextId, Done) and (Done.Status = ErrorNone);
    Lights.Free;
    while Model.Process(1) do ;
    Fire(Driver, Model);
  end;

begin
  Model := TInputModel.Create($1052, $098000);
  Model.Keyboard := True;
  Model.Holding := True;
  Model.Policy.Rights := DriverPciRightDma;
  Completer := TListCompleter.Create;
  Driver := TVirtioInputDriver.Create;
  Driver.Completer := Completer;
  NextId := 10;
  try
    Driver.AddDevice(Model, 'pci:0000:00:05.0', 1, nil);
    Check(Driver.StartDevice(Classes) = ErrorNone, 'virtio-input lights: a keyboard starts');
    Check(Model.Queues[1].Enabled = 1, 'virtio-input lights: its status queue enabled (virtinput_init_vqs)');
    Read := TTestRequest.Create(1, DriverRequestRead, DriverControlInputEvent, 0, SizeOf(TAbiDriverInputReport));
    Driver.StartRequest(Read.Request);
    Move(Read.Buffer[0], Report, SizeOf(Report));
    Check(Completer.Find(1, Done) and (Report.Capabilities = DriverInputKeys or DriverInputLights),
      'virtio-input lights: published with keys and lock lights (EV_LED) ($' + IntToHex(Report.Capabilities, 2) + ')');
    Read.Free;
    Check(SetLights(0) and (Length(Model.StatusEvents) = 0),
      'virtio-input lights: all off as the device starts: nothing sent (the input core passes changes)');
    Check(SetLights(DriverInputLightCapsLock) and (Length(Model.StatusEvents) = 1) and StatusIs(Model, 0, 1, 1),
      'virtio-input lights: Caps Lock on: EV_LED LED_CAPSL 1 on the status queue');
    Check(SetLights(DriverInputLightCapsLock or DriverInputLightNumLock) and (Length(Model.StatusEvents) = 2) and
      StatusIs(Model, 1, 0, 1), 'virtio-input lights: Num Lock on too: only LED_NUML sent');
    Check(SetLights(DriverInputLightScrollLock) and (Length(Model.StatusEvents) = 5) and StatusIs(Model, 2, 0, 0) and
      StatusIs(Model, 3, 1, 0) and StatusIs(Model, 4, 2, 1),
      'virtio-input lights: Scroll Lock alone: LED_NUML 0, LED_CAPSL 0, LED_SCROLLL 1, in code order, no EV_SYN');
    for Index := 1 to 40 do
      SetLights(LongWord(Index and 1) * DriverInputLightCapsLock);
    Check((Length(Model.StatusEvents) = 46) and (Model.DmaFaults = 0),
      'virtio-input lights: status buffers given back as the device reads them (41 more changes, ' +
      IntToStr(Length(Model.StatusEvents)) + ' events)');
    Model.StatusEvents := nil;
    Inc(NextId);
    Lights := TTestRequest.Create(NextId, DriverRequestControl, DriverControlInputLights, 0, 0);
    for Index := 1 to 20 do
    begin
      Lights.Request.Entry.Value := (Index and 1) * DriverInputLightNumLock;
      Driver.StartRequest(Lights.Request);
    end;
    Lights.Free;
    while Model.Process(1) do ;
    Check(Length(Model.StatusEvents) = 16, Format('virtio-input lights: with the device not reading, the changes past ' +
      'its 16 buffers are lost (virtinput_send_status), %d sent', [Length(Model.StatusEvents)]));
  finally
    Driver.Free;
    Completer.Free;
    Model.Free;
  end;
end;

{ --- rtl8139test on a modelled RTL8139 -------------------------------------------- }

type
  TRtl8139Model = class(TPciModelBus)
  protected
    function ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord; override;
    procedure WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord); override;
  public
    Registers: array[0..255] of Byte;
    TransmitAddress: array[0..3] of LongWord;
    ReceiveStart: LongWord;
    WriteOffset: LongWord;
    ReadPointer: Word;
    Looped: LongInt;
    procedure Transmit(Slot: LongWord; Length: LongWord);
  end;

function TRtl8139Model.ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord;
var
  Shift: LongInt;
begin
  Result := 0;
  if Offset = RegisterCommand then
  begin
    Result := Registers[RegisterCommand] and not CommandReset;
    if WriteOffset = (LongWord(ReadPointer) + 16) mod ReceiveRingBytes then
      Result := Result or CommandBufferEmpty;
    Exit;
  end;
  for Shift := 0 to LongInt(Width) - 1 do
    Result := Result or (LongWord(Registers[(Offset + QWord(Shift)) and $FF]) shl (8 * Shift));
end;

procedure TRtl8139Model.WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord);
var
  Shift: LongInt;
begin
  case Offset of
    RegisterTransmitAddress0..RegisterTransmitAddress0 + 12:
      TransmitAddress[(Offset - RegisterTransmitAddress0) div 4] := Value;
    RegisterReceiveBufferStart:
      ReceiveStart := Value;
    RegisterReceiveReadPointer:
      ReadPointer := Word(Value);
    RegisterInterruptStatus:
      PWord(@Registers[RegisterInterruptStatus])^ := PWord(@Registers[RegisterInterruptStatus])^ and not Word(Value);
    RegisterTransmitStatus0..RegisterTransmitStatus0 + 12:
      Transmit((Offset - RegisterTransmitStatus0) div 4, Value and $1FFF);
    RegisterCommand:
      begin
        Registers[RegisterCommand] := Value and not CommandReset;
        if (Value and CommandReset) <> 0 then
        begin
          WriteOffset := 0;
          ReadPointer := $FFF0;
        end;
      end;
  else
    for Shift := 0 to LongInt(Width) - 1 do
      Registers[(Offset + QWord(Shift)) and $FF] := Byte(Value shr (8 * Shift));
  end;
end;

procedure TRtl8139Model.Transmit(Slot: LongWord; Length: LongWord);
var
  Frame: PByte;
  Ring: PByte;
begin
  Frame := DeviceMemory(TransmitAddress[Slot], Length);
  if Frame = nil then
    Exit;
  PLongWord(@Registers[RegisterTransmitStatus0 + Slot * 4])^ := Length or TransmitStatusOk;
  if (PLongWord(@Registers[RegisterTransmitConfiguration])^ and TransmitLoopback) <> TransmitLoopback then
    Exit;
  { As QEMU's rtl8139_do_receive: the header, the frame and its CRC at
    the write offset. }
  Ring := DeviceMemory(ReceiveStart + WriteOffset, 4 + Length + CheckSequenceBytes);
  if Ring <> nil then
  begin
    PWord(Ring)^ := ReceiveHeaderOk;
    PWord(Ring + 2)^ := Length + CheckSequenceBytes;
    Move(Frame^, Ring[4], Length);
    WriteOffset := ((WriteOffset + Length + 8 + 3) and not LongWord(3)) mod ReceiveRingBytes;
    Inc(Looped);
    PWord(@Registers[RegisterInterruptStatus])^ := PWord(@Registers[RegisterInterruptStatus])^ or InterruptReceiveOk;
  end;
  PWord(@Registers[RegisterInterruptStatus])^ := PWord(@Registers[RegisterInterruptStatus])^ or InterruptTransmitOk;
  RaiseInterrupt(GrantPciLineResource);
end;

procedure TestRtl8139;
var
  Model: TRtl8139Model;
  Driver: TRtl8139TestDriver;
  Completer: TListCompleter;
  Classes: TClassDeviceList;
  Request: TTestRequest;
  Done: TCompletion;
  Line: TPciModelInterrupt;
begin
  Model := TRtl8139Model.Create($10EC, $8139, $020000);
  Model.SetBar(0, GrantResourcePorts, 256, False);
  Model.SetBar(1, GrantResourceMemory, 256, False);
  Model.SetLineInterrupt;
  Model.Policy.Rights := DriverPciRightDma or DriverPciRightPorts;
  Model.Registers[0] := $52;
  Model.Registers[1] := $54;
  Completer := TListCompleter.Create;
  Driver := TRtl8139TestDriver.Create;
  Driver.Completer := Completer;
  try
    Driver.AddDevice(Model, 'pci:0000:00:05.0', 1, nil);
    Check(Driver.StartDevice(Classes) = ErrorNone, 'rtl8139test: starts');
    Check((Model.Command and $0005) = $0005, 'rtl8139test: port decoding and bus mastering on');
    Check(Model.BufferCount = 2, 'rtl8139test: its receive ring and transmit buffers in DMA buffers');
    Check(Model.ReceiveStart <> 0, 'rtl8139test: the ring''s device address given to the card');
    Request := TTestRequest.Create(1, DriverRequestControl, Rtl8139TestLoopback, 40, 0);
    Driver.StartRequest(Request.Request);
    Check(Completer.Find(1, Done) and (Done.Value = 40), 'rtl8139test: 40 frames looped back alike (' +
      IntToStr(Done.Value) + ')');
    Check(Model.Looped = 40, 'rtl8139test: through the card''s DMA');
    Line := Model.InterruptOf(GrantPciLineResource);
    Check(not Line.Masked and (Line.Acknowledged >= 1),
      'rtl8139test: INTx taken and acknowledged during the loop, not left masked (' + IntToStr(Line.Acknowledged) + ')');
    Check(PWord(@Model.Registers[RegisterInterruptStatus])^ = 0, 'rtl8139test: the status written back to clear');
    PWord(@Model.Registers[RegisterInterruptStatus])^ := InterruptTransmitOk;
    Model.RaiseInterrupt(GrantPciLineResource);
    Check(Line.Masked, 'model: INTx masked once it fired');
    Fire(Driver, Model);
    Check(not Line.Masked and (PWord(@Model.Registers[RegisterInterruptStatus])^ = 0),
      'rtl8139test: the interrupt acknowledged after the status');
    Request.Free;
    Request := TTestRequest.Create(2, DriverRequestControl, Rtl8139TestHangInterrupt, 0, 0);
    Driver.StartRequest(Request.Request);
    Fire(Driver, Model);
    Check(Line.Masked, 'rtl8139test: hang-irq leaves the line masked, unacknowledged');
    Request.Free;
    Request := TTestRequest.Create(3, DriverRequestControl, Rtl8139TestBadDma, 0, 0);
    Driver.StartRequest(Request.Request);
    Check(Model.DmaFaults = 1, 'rtl8139test: bad-dma makes the card write outside its buffers (a fault)');
    Request.Free;
  finally
    Driver.Free;
    Completer.Free;
    Model.Free;
  end;
end;

begin
  TestPolicy;
  TestManifests;
  TestVirtioRng;
  TestVirtioInput;
  TestVirtioInputLights;
  TestRtl8139;
  FinishChecks('pci-driver-replay-test');
end.
