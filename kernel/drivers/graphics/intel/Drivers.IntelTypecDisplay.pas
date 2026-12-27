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
  Display 11 to 13's Type-C ports in the driver (intel.modeset=on), as
  Linux 7.3.7's i915 drives them (intel_tc.c, intel_hotplug.c,
  intel_hotplug_irq.c, intel_dp.c's detection and oob_hotplug_event,
  intel_dp_mst.c's topology manager per port):

  - at bring-up every VBT output on a Type-C port gets its TC port
    (Drivers.IntelTypecPorts' init with the MMIO, the AUX wells as the
    TC-cold block, and sanitize against the pipes the firmware lit);
  - each port gets a DisplayPort connector (unless a lit pipe's is the
    port's) and MaximumMstSlots connectors for MST streams, all
    disconnected until detection says otherwise, so programs see them
    through the KMS device and the display emulation;
  - the HPD interrupt (GEN11_DE_HPD_IIR's TC and TBT bits, the PCH's SDE
    TC bits) takes the pins at interrupt level and a thread
    (IntelTypec) runs the detection: the port locked (connected for
    AUX), its live status, DPCD over AUX, MSTM_CAP; an MST sink gets the
    topology manager (MST on, the probe) and its ports' connectors
    (Graphics.DpMstConnectors, each bound to a free MST connector with
    the sink's EDID over REMOTE_I2C_READ); an SST sink its EDID; a short
    pulse on an MST port is the manager's ESI; intel_ddi_hotplug's
    Type-C rules (five retries a second apart, the link reset two
    seconds after a DP-alt sink left a lit link), the disconnect work a
    second after the last unlock;
  - the out-of-band hotplug of a Type-C alternate mode
    (Graphics.ConnectorHotplug) for the port whose connector is the
    GPU's ACPI child of its place (intel_acpi_assign_connector_fwnodes);
  - suspend and resume: the TC works flushed, the MST managers
    suspended, then resumed (MST off when the hub is gone).

  Lighting a Type-C or MST connector needs display 12/13's DDI enable
  (the Dekel PHY's PLL and signal levels, link training at a new rate),
  which is not written yet: the atomic check refuses it with that
  reason. Drivers.IntelTypecLinks holds the Type-C steps that enable
  will call, in Linux's order.
}
unit Drivers.IntelTypecDisplay;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Drivers.IntelGpuState;

const
  MaximumMstSlots = 2;

{ The TC ports read and sanitized (after the readout). }
procedure StartIntelTypecPorts(Gpu: PIntelGpu);
{ The ports' connectors (the Gen12 KMS objects, before registration). }
procedure AddIntelTypecKmsObjects(Gpu: PIntelGpu);
{ Why Commit cannot be done (nil: it can): a CRTC on a Type-C or MST
  connector. }
function IntelTypecCommitRefusal(Gpu: PIntelGpu; Commit: PKmsCommit): PChar;
{ The HPD interrupts and the thread (after registration). }
procedure StartIntelTypecHotplug(Gpu: PIntelGpu);
{ The interrupt's part: GEN11_DISPLAY_INT_CTL's Control (interrupt
  level: registers and atomic bits only). }
procedure TakeIntelTypecInterrupts(Gpu: PIntelGpu; Control: LongWord);
procedure SuspendIntelTypec(Gpu: PIntelGpu);
procedure ResumeIntelTypec(Gpu: PIntelGpu);
{ The thread ended, the out-of-band handlers gone. }
procedure StopIntelTypec(Gpu: PIntelGpu);

implementation

uses
  Abi.Graphics,
  Runtime.Memory,
  Memory.KernelHeap,
  Runtime.Atomic,
  Kernel.LedgerOwners,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.Threads,
  Processes.Thread,
  Debug.Output,
  Firmware.AmlNamespace,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Graphics.KmsObjects,
  Graphics.DisplayEmulation,
  Graphics.ConnectorHotplug,
  Graphics.DpMstMessages,
  Graphics.DpMstTopology,
  Graphics.DpMstConnectors,
  Drivers.Edid,
  Drivers.DisplayModes,
  Drivers.IntelMmio,
  Drivers.IntelVbt,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelAux,
  Drivers.IntelModeset,
  Drivers.IntelGen9Outputs,
  Drivers.IntelTypecPorts,
  Drivers.IntelTypecLinks,
  Drivers.IntelTypecPortSetup;

const
  AuxTypecWellIndex = 3;
  AuxThunderboltWellIndex = 9;
  WellWaitMicroseconds = 20000;
  RetryMilliseconds = 1000;
  DpcdCapabilityBytes = 16;
  EdidBytes = 128;
  MaximumWidth = 5120;
  MaximumHeight = 4096;
  LightingRefusal: PChar = 'lighting a Type-C or MST connector needs the display 12/13 DDI enable ' +
    '(Dekel PHY PLL, signal levels, link training at a new rate), not written yet';

type
  PTypecDisplay = ^TTypecDisplay;

  PTypecOutput = ^TTypecOutput;
  TTypecOutput = record
    Display: PTypecDisplay;
    Tc: TIntelTcPort;
    DdiPort: LongInt;
    AuxIndex: LongInt;
    { The pipe the firmware lit on the port, or -1. }
    LitPipe: LongInt;
    Encoder: LongInt;
    Connector: LongInt;
    MstSlots: array[0..MaximumMstSlots - 1] of LongInt;
    { The MST entry each slot shows (-1: free). }
    SlotEntry: array[0..MaximumMstSlots - 1] of LongInt;
    Connected: Boolean;
    Dpcd: array[0..DpcdCapabilityBytes - 1] of Byte;
    Edid: array[0..EdidBytes - 1] of Byte;
    HasEdid: Boolean;
    Manager: PDpMstManager;
    IsMst: Boolean;
    Table: TDpMstConnectorTable;
    Retries: LongInt;
    RetryAt: QWord;
    DisconnectAt: QWord;
    LinkResetAt: QWord;
    FirmwareNode: Pointer;
    OobRegistered: Boolean;
  end;

  TTypecDisplay = record
    Gpu: PIntelGpu;
    Count: LongInt;
    Outputs: array[0..MaximumTcPorts - 1] of TTypecOutput;
    { The TC ports, AUX and the managers (tc->lock; the owner of the
      managers' calls). }
    Lock: TMutex;
    AuxWellHolds: array[0..15] of LongInt;
    Blocked: Boolean;
    { intel_dp_oob_hotplug_event's state (under the registry's mutex)
      and the pins it raised (atomic). }
    OobLastState: LongWord;
    OobEvents: PtrUInt;
  end;

function DisplayOf(Gpu: PIntelGpu): PTypecDisplay;
begin
  Result := PTypecDisplay(Gpu^.TypecDisplay);
end;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ --- The TC port's access ------------------------------------------------------ }

function ReadMmio(Context: Pointer; Address: LongWord): LongWord;
begin
  Result := IntelRead32(PTypecOutput(Context)^.Display^.Gpu^.Mmio, Address);
end;

procedure WriteMmio(Context: Pointer; Address, Value: LongWord);
begin
  IntelWrite32(PTypecOutput(Context)^.Display^.Gpu^.Mmio, Address, Value);
end;

{ The AUX wells (ICL_PWR_WELL_CTL_AUX2: TC1 index 3, TBT1 index 9) are
  the TC-cold block on display 13 and the AUX power of the main link; the
  other domains' wells are the firmware's, kept on. }
function WellIndexOf(Power: TIntelTcPower; TcPort: LongInt): LongInt;
begin
  case Power of
    TcPowerLegacyAux: Result := AuxTypecWellIndex + TcPort;
    TcPowerTbtAux: Result := AuxThunderboltWellIndex + TcPort;
  else
    Result := -1;
  end;
end;

procedure PowerGetWell(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
var
  Display: PTypecDisplay;
  Index: LongInt;
  Request: LongWord;
begin
  Display := PTypecOutput(Context)^.Display;
  Index := WellIndexOf(Power, TcPort);
  if (Index < 0) or (Display^.Gpu^.Facts.DisplayVersion < 12) then
    Exit;
  Inc(Display^.AuxWellHolds[Index]);
  if Display^.AuxWellHolds[Index] > 1 then
    Exit;
  Request := LongWord(1) shl (2 * Index + 1);
  IntelWrite32(Display^.Gpu^.Mmio, PowerWellAuxDriverRequests,
    IntelRead32(Display^.Gpu^.Mmio, PowerWellAuxDriverRequests) or Request);
  IntelSpinFor(Display^.Gpu^.Mmio, PowerWellAuxDriverRequests, Request shr 1, Request shr 1, WellWaitMicroseconds);
end;

procedure PowerPutWell(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
var
  Display: PTypecDisplay;
  Index: LongInt;
begin
  Display := PTypecOutput(Context)^.Display;
  Index := WellIndexOf(Power, TcPort);
  if (Index < 0) or (Display^.Gpu^.Facts.DisplayVersion < 12) or (Display^.AuxWellHolds[Index] = 0) then
    Exit;
  Dec(Display^.AuxWellHolds[Index]);
  if Display^.AuxWellHolds[Index] = 0 then
    IntelWrite32(Display^.Gpu^.Mmio, PowerWellAuxDriverRequests,
      IntelRead32(Display^.Gpu^.Mmio, PowerWellAuxDriverRequests) and not (LongWord(1) shl (2 * Index + 1)));
end;

procedure DelayFor(Context: Pointer; Microseconds: LongWord);
begin
  SleepMilliseconds((Microseconds + 999) div 1000);
end;

{ --- Bring-up ----------------------------------------------------------------- }

procedure LogPort(Output: PTypecOutput);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('Type-C port ');
  DebugWrite(@Output^.Tc.Name[0]);
  DebugWrite(': ');
  DebugWrite(TcModeName(Output^.Tc.Mode));
  DebugWrite(' after sanitize, ');
  if Output^.LitPipe >= 0 then
  begin
    DebugWrite('lit on pipe ');
    DebugWrite(PipeLetter(Output^.LitPipe));
    DebugWrite(' (its link kept)');
  end
  else
    DebugWrite('dark');
  if Output^.Tc.LastProblem <> nil then
  begin
    DebugWrite(', ');
    DebugWrite(Output^.Tc.LastProblem);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure StartIntelTypecPorts(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Output: PTypecOutput;
  Access: TIntelTcAccess;
  Index: LongInt;
  Pipe: LongInt;
  Child: PIntelVbtChild;
  TcPort: LongInt;
  Count: LongInt;
begin
  Count := IntelTypecPortCount(Gpu);
  if not Gpu^.ModesetAllowed or (Count = 0) or (Gpu^.Facts.DisplayVersion < 11) or
     (Gpu^.Facts.DisplayVersion > 13) then
    Exit;
  Display := AllocateZeroedKernelMemory(SizeOf(TTypecDisplay));
  if Display = nil then
    Exit;
  Display^.Gpu := Gpu;
  InitializeMutex(Display^.Lock);
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
  begin
    Child := @Gpu^.Vbt.Children[Index];
    TcPort := Child^.Port - IntelTcDdiPort(Gpu^.Facts.DisplayVersion, 0);
    if (TcPort < 0) or (TcPort >= Count) or (Display^.Count >= MaximumTcPorts) or
       not (Child^.IsDisplayPort or Child^.IsTypeC) then
      Continue;
    Output := @Display^.Outputs[Display^.Count];
    Output^.Display := Display;
    Output^.DdiPort := Child^.Port;
    Output^.AuxIndex := AuxIndexOf(Gpu, Child^.AuxChannel);
    Output^.LitPipe := -1;
    Output^.Encoder := -1;
    Output^.Connector := -1;
    Output^.MstSlots[0] := -1;
    Output^.MstSlots[1] := -1;
    Output^.SlotEntry[0] := -1;
    Output^.SlotEntry[1] := -1;
    for Pipe := 0 to MaximumIntelPipes - 1 do
      if Gpu^.Pipes[Pipe].Readout.Lit and (Gpu^.Pipes[Pipe].Readout.Port = Child^.Port) then
        Output^.LitPipe := Pipe;
    Access.Context := Output;
    Access.Read := @ReadMmio;
    Access.Write := @WriteMmio;
    Access.PowerGet := @PowerGetWell;
    Access.PowerPut := @PowerPutWell;
    Access.Delay := @DelayFor;
    { intel_tc_port_init, then intel_tc_port_sanitize_mode against the
      readout (intel_modeset_setup's sanitize of the encoders). }
    IntelTcPortInit(@Output^.Tc, Access, Gpu^.Facts.DisplayVersion, TcPort,
      IntelTcIsLegacy(Child^.IsTypeC, Child^.IsThunderbolt, Child^.IsHdmi, Child^.IsDisplayPort));
    Output^.Tc.LaneReversal := Child^.LaneReversal;
    IntelTcPortSanitizeMode(@Output^.Tc, Output^.LitPipe >= 0);
    Inc(Display^.Count);
  end;
  if Display^.Count = 0 then
  begin
    FreeKernelMemory(Display);
    Exit;
  end;
  Gpu^.TypecDisplay := Display;
  for Index := 0 to Display^.Count - 1 do
    LogPort(@Display^.Outputs[Index]);
end;

procedure AddIntelTypecKmsObjects(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Output: PTypecOutput;
  Index: LongInt;
  Slot: LongInt;
  Pipe: LongInt;
  Crtcs: LongWord;
begin
  Display := DisplayOf(Gpu);
  if Display = nil then
    Exit;
  Crtcs := 0;
  for Pipe := 0 to MaximumIntelPipes - 1 do
    if Gpu^.Pipes[Pipe].Crtc >= 0 then
      Crtcs := Crtcs or (LongWord(1) shl Gpu^.Pipes[Pipe].Crtc);
  if Crtcs = 0 then
    Exit;
  for Index := 0 to Display^.Count - 1 do
  begin
    Output := @Display^.Outputs[Index];
    if Output^.LitPipe >= 0 then
      Output^.Connector := Gpu^.Pipes[Output^.LitPipe].Connector
    else
    begin
      Output^.Encoder := AddKmsEncoder(@Gpu^.Graphics, DrmModeEncoderTmds, Crtcs);
      if Output^.Encoder < 0 then
        Continue;
      Output^.Connector := AddKmsConnector(@Gpu^.Graphics, DrmModeConnectorDisplayPort, Output^.Encoder);
      if Output^.Connector >= 0 then
        Gpu^.Graphics.Kms.Connectors[Output^.Connector].Status := DrmConnectionDisconnected;
    end;
    { intel_dp_mst_encoder_init: the MST streams' encoder and the
      connectors the topology's ports are shown on. }
    Output^.Encoder := AddKmsEncoder(@Gpu^.Graphics, DrmModeEncoderDpmst, Crtcs);
    if Output^.Encoder < 0 then
      Continue;
    for Slot := 0 to MaximumMstSlots - 1 do
    begin
      Output^.MstSlots[Slot] := AddKmsConnector(@Gpu^.Graphics, DrmModeConnectorDisplayPort, Output^.Encoder);
      if Output^.MstSlots[Slot] >= 0 then
        Gpu^.Graphics.Kms.Connectors[Output^.MstSlots[Slot]].Status := DrmConnectionDisconnected;
    end;
  end;
end;

function IntelTypecCommitRefusal(Gpu: PIntelGpu; Commit: PKmsCommit): PChar;
var
  Display: PTypecDisplay;
  Output: PTypecOutput;
  Index: LongInt;
  Slot: LongInt;
begin
  Result := nil;
  Display := DisplayOf(Gpu);
  if Display = nil then
    Exit;
  for Index := 0 to Display^.Count - 1 do
  begin
    Output := @Display^.Outputs[Index];
    if (Output^.LitPipe < 0) and (Output^.Connector >= 0) and (Commit^.State.Connectors[Output^.Connector].Crtc >= 0) then
      Exit(LightingRefusal);
    for Slot := 0 to MaximumMstSlots - 1 do
      if (Output^.MstSlots[Slot] >= 0) and (Commit^.State.Connectors[Output^.MstSlots[Slot]].Crtc >= 0) then
        Exit(LightingRefusal);
  end;
end;

{ --- The MST manager's AUX ----------------------------------------------------- }

function ManagerRead(Context: Pointer; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
var
  Output: PTypecOutput;
begin
  Output := PTypecOutput(Context);
  if ReadIntelDpcd(Output^.Display^.Gpu, Output^.AuxIndex, Address, Buffer, Count) then
    Result := Count
  else
    Result := DpMstErrorIo;
end;

function ManagerWrite(Context: Pointer; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
var
  Output: PTypecOutput;
begin
  Output := PTypecOutput(Context);
  if WriteIntelDpcd(Output^.Display^.Gpu, Output^.AuxIndex, Address, Buffer, Count) then
    Result := Count
  else
    Result := DpMstErrorIo;
end;

procedure ManagerSleep(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

procedure ManagerHotplug(Context: Pointer);
begin
  { The thread syncs the connectors after each probe and ESI. }
end;

function ManagerOf(Output: PTypecOutput): PDpMstManager;
var
  Aux: TDpMstAux;
begin
  if Output^.Manager = nil then
  begin
    Output^.Manager := AllocateZeroedKernelMemory(SizeOf(TDpMstManager));
    if Output^.Manager = nil then
      Exit(nil);
    Aux.Context := Output;
    Aux.Read := @ManagerRead;
    Aux.Write := @ManagerWrite;
    Aux.Sleep := @ManagerSleep;
    Aux.Hotplug := @ManagerHotplug;
    InitializeDpMstManager(Output^.Manager, Aux);
    if Output^.Connector >= 0 then
      InitializeDpMstConnectors(Output^.Table, Output^.Display^.Gpu^.Graphics.Kms.Connectors[Output^.Connector].Header.Id)
    else
      InitializeDpMstConnectors(Output^.Table, 0);
  end;
  Result := Output^.Manager;
end;

{ --- Publishing --------------------------------------------------------------- }

function ModesOfEdid(Edid: PByte; out Modes: array of TDrmModeModeinfo): LongInt;
var
  Descriptor: LongInt;
  Timing: TEdidDetailedTiming;
  List: TDisplayModeList;
  Limits: TDisplayModeLimits;
  Entry: LongInt;
  Index: LongInt;
  Mode: TDrmModeModeinfo;
  Listed: Boolean;
begin
  Result := 0;
  if Edid <> nil then
  begin
    for Descriptor := 0 to 3 do
      if (Result <= High(Modes)) and ReadEdidDetailedTiming(Edid, Descriptor, Timing) and not Timing.Interlaced then
      begin
        Modes[Result] := ModeOfTiming(Timing, Result = 0);
        Inc(Result);
      end;
    ZeroMemory(@Limits, SizeOf(Limits));
    Limits.MaximumWidth := MaximumWidth;
    Limits.MaximumHeight := MaximumHeight;
    Limits.FramebufferBytes := QWord(MaximumWidth) * MaximumHeight * 4;
    BeginModeList(List, Limits);
    AddEdidModes(Edid, List);
    for Entry := 0 to List.Count - 1 do
    begin
      Listed := False;
      for Index := 0 to Result - 1 do
        if (Modes[Index].Hdisplay = List.Modes[Entry].Width) and (Modes[Index].Vdisplay = List.Modes[Entry].Height) then
          Listed := True;
      if Listed or (Result > High(Modes)) then
        Continue;
      Mode := MakeKmsMode(List.Modes[Entry].Width, List.Modes[Entry].Height, 60, False);
      Modes[Result] := Mode;
      Inc(Result);
    end;
  end;
  if Result = 0 then
  begin
    Modes[0] := MakeKmsMode(1024, 768, 60, True);
    Result := 1;
  end;
end;

{ A connector's state (the device's Lock held). }
procedure PublishConnector(Gpu: PIntelGpu; Connector: LongInt; Connected: Boolean; Edid: PByte);
var
  Modes: array[0..MaximumConnectorModes - 1] of TDrmModeModeinfo;
  Count: LongInt;
  Size: TEdidSize;
  Width: LongWord;
  Height: LongWord;
  EdidBytes: LongWord;
begin
  if Connector < 0 then
    Exit;
  Width := 0;
  Height := 0;
  EdidBytes := 0;
  if (Edid <> nil) and ParseEdid(Edid, Size) then
  begin
    Width := Size.WidthMillimetres;
    Height := Size.HeightMillimetres;
    EdidBytes := EdidBytes;
  end
  else
    Edid := nil;
  if not Connected then
  begin
    Modes[0] := MakeKmsMode(1024, 768, 60, True);
    SetKmsConnectorModes(@Gpu^.Graphics, Connector, DrmConnectionDisconnected, Modes[0..0], 0, 0, nil, 0);
    Gpu^.Graphics.Kms.Connectors[Connector].ModeCount := 0;
    Exit;
  end;
  Count := ModesOfEdid(Edid, Modes);
  SetKmsConnectorModes(@Gpu^.Graphics, Connector, DrmConnectionConnected, Modes[0..Count - 1], Width, Height, Edid,
    EdidBytes);
end;

procedure ChangeConnector(Gpu: PIntelGpu; Connector: LongInt; Connected: Boolean; Edid: PByte);
begin
  if Connector < 0 then
    Exit;
  AcquireMutex(Gpu^.Graphics.Lock);
  PublishConnector(Gpu, Connector, Connected, Edid);
  ReleaseMutex(Gpu^.Graphics.Lock);
  ChangeEmulatedConnector(@Gpu^.Graphics, Connector);
end;

procedure LogMstConnector(Output: PTypecOutput; Entry: LongInt; Slot: LongInt; Connected: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('MST on ');
  DebugWrite(@Output^.Tc.Name[0]);
  DebugWrite(': ');
  DebugWrite(@Output^.Table.Entries[Entry].Path[0]);
  if Connected then
    DebugWrite(' connected')
  else
    DebugWrite(' disconnected');
  if Slot >= 0 then
  begin
    DebugWrite(', shown as connector ');
    DebugWriteDecimal(Slot);
  end
  else if Connected then
    DebugWrite(', no free MST connector');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The topology's connectors after a probe or ESI: removed entries free
  their slots, connected entries without one take a free slot (their
  EDID read over REMOTE_I2C_READ first), disconnected ones give theirs
  back. The output's Lock held; publishing takes the device's. }
procedure SyncMstConnectors(Output: PTypecOutput);
var
  Gpu: PIntelGpu;
  Removed: array[0..DpMstMaximumConnectors - 1] of LongInt;
  RemovedCount: LongInt;
  Added: LongInt;
  Index: LongInt;
  Slot: LongInt;
  Entry: LongInt;
  Edid: array[0..EdidBytes - 1] of Byte;
  HasEdid: Boolean;
  Changed: array[0..MaximumMstSlots - 1] of Boolean;
  SlotEdids: array[0..MaximumMstSlots - 1, 0..EdidBytes - 1] of Byte;
  SlotHasEdid: array[0..MaximumMstSlots - 1] of Boolean;
begin
  Gpu := Output^.Display^.Gpu;
  for Slot := 0 to MaximumMstSlots - 1 do
  begin
    Changed[Slot] := False;
    SlotHasEdid[Slot] := False;
  end;
  if Output^.IsMst then
    DpMstSyncConnectors(Output^.Manager, Output^.Table, Added, Removed, RemovedCount)
  else
    DpMstDropConnectors(Output^.Table, Removed, RemovedCount);
  for Index := 0 to RemovedCount - 1 do
    for Slot := 0 to MaximumMstSlots - 1 do
      if (Removed[Index] >= 0) and (Removed[Index] = Output^.MstSlots[Slot]) then
      begin
        Output^.SlotEntry[Slot] := -1;
        Changed[Slot] := True;
      end;
  for Entry := 0 to DpMstMaximumConnectors - 1 do
  begin
    if not Output^.Table.Entries[Entry].InUse then
      Continue;
    Slot := -1;
    for Index := 0 to MaximumMstSlots - 1 do
      if Output^.SlotEntry[Index] = Entry then
        Slot := Index;
    if Output^.Table.Entries[Entry].Connected and (Slot < 0) then
    begin
      for Index := 0 to MaximumMstSlots - 1 do
        if (Slot < 0) and (Output^.SlotEntry[Index] < 0) and (Output^.MstSlots[Index] >= 0) then
          Slot := Index;
      if Slot < 0 then
      begin
        LogMstConnector(Output, Entry, -1, True);
        Continue;
      end;
      HasEdid := DpMstReadEdidBlock(Output^.Manager, Output^.Table.Entries[Entry].Branch,
        Output^.Table.Entries[Entry].PortNumber, 0, @Edid[0]) = EdidBytes;
      Output^.SlotEntry[Slot] := Entry;
      Output^.Table.Entries[Entry].Slot := Output^.MstSlots[Slot];
      SlotHasEdid[Slot] := HasEdid;
      if HasEdid then
        CopyMemory(@SlotEdids[Slot][0], @Edid[0], EdidBytes);
      Changed[Slot] := True;
      LogMstConnector(Output, Entry, Output^.MstSlots[Slot], True);
    end
    else if not Output^.Table.Entries[Entry].Connected and (Slot >= 0) then
    begin
      Output^.SlotEntry[Slot] := -1;
      Output^.Table.Entries[Entry].Slot := -1;
      Changed[Slot] := True;
      LogMstConnector(Output, Entry, -1, False);
    end;
  end;
  for Slot := 0 to MaximumMstSlots - 1 do
    if Changed[Slot] then
    begin
      if SlotHasEdid[Slot] then
        ChangeConnector(Gpu, Output^.MstSlots[Slot], Output^.SlotEntry[Slot] >= 0, @SlotEdids[Slot][0])
      else
        ChangeConnector(Gpu, Output^.MstSlots[Slot], Output^.SlotEntry[Slot] >= 0, nil);
    end;
end;

{ --- Detection ---------------------------------------------------------------- }

procedure LogDetection(Output: PTypecOutput; Live: Boolean; DpcdRead: Boolean; Mst: LongInt);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('hotplug: Type-C port ');
  DebugWrite(@Output^.Tc.Name[0]);
  DebugWrite(' (');
  DebugWrite(TcModeName(Output^.Tc.Mode));
  DebugWrite(', pin assignment ');
  DebugWriteCharacter(TcPinAssignmentLetter(Output^.Tc.PinAssignment));
  DebugWrite(', ');
  DebugWriteDecimal(Output^.Tc.MaximumLanes);
  DebugWrite(' lanes): ');
  if not Live then
    DebugWriteLine('nothing connected')
  else if not DpcdRead then
    DebugWriteLine('live, but no DPCD answer')
  else
  begin
    DebugWrite('DPCD ');
    DebugWriteDecimal(Output^.Dpcd[0] shr 4);
    DebugWrite('.');
    DebugWriteDecimal(Output^.Dpcd[0] and $F);
    DebugWrite(', ');
    DebugWriteDecimal(LongWord(Output^.Dpcd[1]) * 27000);
    DebugWrite(' kHz x');
    DebugWriteDecimal(Output^.Dpcd[2] and $1F);
    case Mst of
      1: DebugWriteLine(', MST');
      2: DebugWriteLine(', SST with sideband messages');
    else
      if Output^.HasEdid then
        DebugWriteLine(', SST, EDID read')
      else
        DebugWriteLine(', SST, no EDID');
    end;
  end;
  DebugEndMessage;
end;

{ intel_dp_detect for a Type-C port; the hotplug state
  (IntelHotplugChanged when the connection or MST changed). }
function DetectOutput(Output: PTypecOutput): LongInt;
var
  Display: PTypecDisplay;
  Gpu: PIntelGpu;
  Live: Boolean;
  DpcdRead: Boolean;
  WasConnected: Boolean;
  WasMst: Boolean;
  Mst: LongInt;
  Manager: PDpMstManager;
begin
  Display := Output^.Display;
  Gpu := Display^.Gpu;
  WasConnected := Output^.Connected;
  WasMst := Output^.IsMst;
  Mst := 0;
  DpcdRead := False;
  AcquireMutex(Display^.Lock);
  IntelTcPortLock(@Output^.Tc, 1);
  Live := IntelTcPortConnected(@Output^.Tc);
  if Live and (Output^.AuxIndex >= 0) then
    DpcdRead := ReadIntelDpcd(Gpu, Output^.AuxIndex, 0, @Output^.Dpcd[0], DpcdCapabilityBytes);
  Output^.HasEdid := False;
  if DpcdRead then
  begin
    Manager := ManagerOf(Output);
    if Manager <> nil then
      Mst := DpReadMstCapability(Manager);
    if (Mst = 1) and not Output^.IsMst then
    begin
      { intel_dp_mst_configure / drm_dp_mst_topology_mgr_set_mst. }
      Output^.IsMst := DpMstSetMst(Manager, True) = 0;
      if Output^.IsMst then
        DpMstProbe(Manager);
    end
    else if (Mst <> 1) and Output^.IsMst then
    begin
      DpMstSetMst(Manager, False);
      Output^.IsMst := False;
    end;
    if not Output^.IsMst then
      Output^.HasEdid := ReadIntelEdidOverAux(Gpu, Output^.AuxIndex, 0, @Output^.Edid[0]) and
        (Output^.Edid[0] = 0) and (Output^.Edid[1] = $FF);
  end
  else if Output^.IsMst then
  begin
    DpMstSetMst(Output^.Manager, False);
    Output^.IsMst := False;
  end;
  Output^.Connected := DpcdRead;
  SyncMstConnectors(Output);
  IntelTcPortUnlock(@Output^.Tc);
  if Output^.Tc.DisconnectPending then
    Output^.DisconnectAt := ClockNanoseconds + QWord(TcDisconnectDelayMilliseconds) * NanosecondsPerMillisecond;
  ReleaseMutex(Display^.Lock);
  LogDetection(Output, Live, DpcdRead, Mst);
  if (WasConnected = Output^.Connected) and (WasMst = Output^.IsMst) then
    Exit(IntelHotplugUnchanged);
  Result := IntelHotplugChanged;
  { The SST connector: disconnected while the port runs MST, as Linux
    reports it. }
  if Output^.LitPipe < 0 then
  begin
    if Output^.HasEdid then
      ChangeConnector(Gpu, Output^.Connector, Output^.Connected and not Output^.IsMst, @Output^.Edid[0])
    else
      ChangeConnector(Gpu, Output^.Connector, Output^.Connected and not Output^.IsMst, nil);
  end;
end;

procedure LogLinkReset(Output: PTypecOutput; Needed: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('Port ');
  DebugWrite(@Output^.Tc.Name[0]);
  if Needed then
    DebugWriteLine(': TypeC DP-alt sink disconnected, resetting link (its output darkened; the re-enable needs ' +
      'the display 12/13 DDI enable)')
  else
    DebugWriteLine(': the DP-alt sink is back, no link reset');
  DebugEndMessage;
end;

{ intel_ddi_hotplug for a Type-C port. }
procedure HotplugOutput(Output: PTypecOutput; Now: QWord);
var
  State: LongInt;
  Scheduled: Boolean;
begin
  State := DetectOutput(Output);
  AcquireMutex(Output^.Display^.Lock);
  State := IntelTcDdiHotplug(@Output^.Tc, State, Output^.Retries, Output^.IsMst, Scheduled);
  ReleaseMutex(Output^.Display^.Lock);
  if Scheduled then
    Output^.LinkResetAt := Now + QWord(TcLinkResetDelayMilliseconds) * NanosecondsPerMillisecond;
  if State = IntelHotplugRetry then
  begin
    Inc(Output^.Retries);
    Output^.RetryAt := Now + QWord(RetryMilliseconds) * NanosecondsPerMillisecond;
  end
  else
  begin
    Output^.Retries := 0;
    Output^.RetryAt := 0;
  end;
end;

{ intel_dp_hpd_pulse's short pulse on an MST port: the ESI. }
function ShortPulse(Output: PTypecOutput): Boolean;
begin
  Result := False;
  if not Output^.IsMst then
    Exit;
  AcquireMutex(Output^.Display^.Lock);
  IntelTcPortLock(@Output^.Tc, 1);
  Result := DpMstPollEsi(Output^.Manager);
  if Output^.Manager^.ProbeWanted then
    DpMstProbe(Output^.Manager);
  SyncMstConnectors(Output);
  IntelTcPortUnlock(@Output^.Tc);
  ReleaseMutex(Output^.Display^.Lock);
  Result := True;
end;

procedure RunWorks(Output: PTypecOutput; Now: QWord);
var
  Needed: Boolean;
begin
  if (Output^.DisconnectAt <> 0) and (Now >= Output^.DisconnectAt) then
  begin
    Output^.DisconnectAt := 0;
    AcquireMutex(Output^.Display^.Lock);
    if Output^.Tc.DisconnectPending then
      IntelTcPortDisconnectIdle(@Output^.Tc);
    ReleaseMutex(Output^.Display^.Lock);
  end;
  if (Output^.LinkResetAt <> 0) and (Now >= Output^.LinkResetAt) then
  begin
    Output^.LinkResetAt := 0;
    AcquireMutex(Output^.Display^.Lock);
    Needed := IntelTcPortLinkResetWork(@Output^.Tc);
    ReleaseMutex(Output^.Display^.Lock);
    LogLinkReset(Output, Needed);
    if Needed and (Output^.LitPipe >= 0) then
      ChangeConnector(Output^.Display^.Gpu, Output^.Connector, False, nil);
  end;
  if (Output^.RetryAt <> 0) and (Now >= Output^.RetryAt) then
  begin
    Output^.RetryAt := 0;
    HotplugOutput(Output, Now);
  end;
end;

function NextTimeout(Display: PTypecDisplay; Now: QWord): QWord;
var
  Index: LongInt;
  Due: QWord;

  procedure Take(At: QWord);
  begin
    if At = 0 then
      Exit;
    if At <= Now then
      Due := 0
    else if (At - Now) div NanosecondsPerMillisecond + 1 < Due then
      Due := (At - Now) div NanosecondsPerMillisecond + 1;
  end;

begin
  Due := InfiniteTimeout;
  for Index := 0 to Display^.Count - 1 do
  begin
    Take(Display^.Outputs[Index].DisconnectAt);
    Take(Display^.Outputs[Index].LinkResetAt);
    Take(Display^.Outputs[Index].RetryAt);
  end;
  Result := Due;
end;

procedure RunTypecThread(Context: Pointer);
var
  Gpu: PIntelGpu;
  Display: PTypecDisplay;
  Index: LongInt;
  Pins: LongWord;
  LongPins: LongWord;
  Bit: LongWord;
  Now: QWord;
  First: Boolean;
begin
  Gpu := PIntelGpu(Context);
  Display := DisplayOf(Gpu);
  First := True;
  repeat
    if First then
      WaitForEventWithOptions(Gpu^.TypecWakeup, 0, False)
    else
      WaitForEventWithOptions(Gpu^.TypecWakeup, NextTimeout(Display, ClockNanoseconds), False);
    if Gpu^.ThreadsStopping then
      Break;
    if Display^.Blocked then
      Continue;
    Pins := LongWord(AtomicExchange(Gpu^.PendingTypecPins, 0));
    LongPins := LongWord(AtomicExchange(Gpu^.PendingTypecLong, 0));
    { Out-of-band events are long pulses (intel_hpd_schedule_detection). }
    Bit := LongWord(AtomicExchange(Display^.OobEvents, 0));
    Pins := Pins or Bit;
    LongPins := LongPins or Bit;
    Now := ClockNanoseconds;
    for Index := 0 to Display^.Count - 1 do
    begin
      Bit := LongWord(1) shl Display^.Outputs[Index].Tc.TcPort;
      if First or ((LongPins and Bit) <> 0) then
      begin
        Display^.Outputs[Index].Retries := 0;
        HotplugOutput(@Display^.Outputs[Index], Now);
      end
      else if (Pins and Bit) <> 0 then
      begin
        if not ShortPulse(@Display^.Outputs[Index]) then
          HotplugOutput(@Display^.Outputs[Index], Now);
      end;
      RunWorks(@Display^.Outputs[Index], ClockNanoseconds);
    end;
    First := False;
  until Gpu^.ThreadsStopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Gpu^.TypecEnded);
end;

{ --- Interrupts ---------------------------------------------------------------- }

function PortMask(Display: PTypecDisplay): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Display^.Count - 1 do
    Result := Result or (LongWord(1) shl Display^.Outputs[Index].Tc.TcPort);
end;

{ gen11_hpd_irq_setup (with icp_hpd_irq_setup's TC half) and
  gen11_de_irq_postinstall's DE HPD IER. }
procedure SetUpHotplugInterrupts(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Ports: LongWord;
  All: LongWord;
begin
  Display := DisplayOf(Gpu);
  Ports := PortMask(Display);
  All := (LongWord(1) shl MaximumTcPorts) - 1;
  IntelWrite32(Gpu^.Mmio, Gen11DeHpdIer, IntelRead32(Gpu^.Mmio, Gen11DeHpdIer) or Gen11TcHotplugIrqBits(All));
  IntelWrite32(Gpu^.Mmio, Gen11DeHpdImr, Gen11HotplugMaskValue(IntelRead32(Gpu^.Mmio, Gen11DeHpdImr), All, Ports));
  IntelRead32(Gpu^.Mmio, Gen11DeHpdImr);
  IntelWrite32(Gpu^.Mmio, Gen11TcHotplugControl, TcHotplugControlValue(IntelRead32(Gpu^.Mmio, Gen11TcHotplugControl),
    Ports));
  IntelWrite32(Gpu^.Mmio, Gen11TbtHotplugControl,
    TcHotplugControlValue(IntelRead32(Gpu^.Mmio, Gen11TbtHotplugControl), Ports));
  { The PCH's (ICP and later): the filter count, the TC pins in SDEIER and
    SDEIMR, SHOTPLUG_CTL_TC. }
  IntelWrite32(Gpu^.Mmio, SouthHotplugFilterCount, SouthHotplugFilterCount250);
  IntelWrite32(Gpu^.Mmio, SouthInterruptEnable, IntelRead32(Gpu^.Mmio, SouthInterruptEnable) or IcpTcHotplugIrqBits(All));
  IntelWrite32(Gpu^.Mmio, SouthInterruptMask, (IntelRead32(Gpu^.Mmio, SouthInterruptMask) or IcpTcHotplugIrqBits(All)) and
    not IcpTcHotplugIrqBits(Ports));
  IntelWrite32(Gpu^.Mmio, SouthTcHotplugControl, TcHotplugControlValue(IntelRead32(Gpu^.Mmio, SouthTcHotplugControl),
    Ports));
end;

procedure TakeIntelTypecInterrupts(Gpu: PIntelGpu; Control: LongWord);
var
  Iir: LongWord;
  TcControl: LongWord;
  TbtControl: LongWord;
  Pins: LongWord;
  LongPins: LongWord;
begin
  if not Gpu^.TypecThreadStarted then
    Exit;
  Pins := 0;
  LongPins := 0;
  if (Control and Gen11DisplayHpdInterrupt) <> 0 then
  begin
    Iir := IntelRead32(Gpu^.Mmio, Gen11DeHpdIir);
    if Iir <> 0 then
    begin
      IntelWrite32(Gpu^.Mmio, Gen11DeHpdIir, Iir);
      { intel_de_rmw(..., 0, 0): the sticky detect bits cleared. }
      TcControl := IntelRead32(Gpu^.Mmio, Gen11TcHotplugControl);
      IntelWrite32(Gpu^.Mmio, Gen11TcHotplugControl, TcControl);
      TbtControl := IntelRead32(Gpu^.Mmio, Gen11TbtHotplugControl);
      IntelWrite32(Gpu^.Mmio, Gen11TbtHotplugControl, TbtControl);
      DecodeGen11TcHotplug(Iir, TcControl, TbtControl, Pins, LongPins);
    end;
  end;
  if (Control and Gen11DisplayPchInterrupt) <> 0 then
  begin
    { gen8_de_irq_handler: SDEIIR cleared whole after icp_irq_handler,
      which takes the TC pins (the combo pins and GMBUS are not this
      driver's yet). }
    Iir := IntelRead32(Gpu^.Mmio, SouthInterruptIdentity);
    if Iir <> 0 then
    begin
      if (Iir and IcpTcHotplugIrqBits((LongWord(1) shl MaximumTcPorts) - 1)) <> 0 then
      begin
        TcControl := IntelRead32(Gpu^.Mmio, SouthTcHotplugControl);
        IntelWrite32(Gpu^.Mmio, SouthTcHotplugControl, TcControl);
        DecodeIcpTcHotplug(Iir, TcControl, Pins, LongPins);
      end;
      IntelWrite32(Gpu^.Mmio, SouthInterruptIdentity, Iir);
    end;
  end;
  if Pins = 0 then
    Exit;
  AtomicOr(Gpu^.PendingTypecLong, LongPins);
  AtomicOr(Gpu^.PendingTypecPins, Pins);
end;

{ --- Out-of-band hotplug ------------------------------------------------------- }

procedure HandleOobHotplug(Context: Pointer; Connected: Boolean);
var
  Output: PTypecOutput;
  Events: LongWord;
begin
  Output := PTypecOutput(Context);
  Events := 0;
  { The registry's mutex serializes the handlers: the last state is
    theirs alone. }
  if IntelDpOobHotplugEvent(Output^.Display^.OobLastState, Events, Output^.Tc.TcPort, Connected) then
  begin
    AtomicOr(Output^.Display^.OobEvents, Events);
    SignalEvent(Output^.Display^.Gpu^.TypecWakeup);
  end;
end;

{ intel_acpi_assign_connector_fwnodes: the connectors in Linux's order
  (the VBT's outputs, a DP connector then an HDMI one for each) take the
  GPU's ACPI child devices in turn. }
procedure AssignFirmwareNodes(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Companion: PAmlNode;
  Children: array[0..31] of PAmlNode;
  Count: LongInt;
  Child: PAmlNode;
  Ordinal: LongInt;
  Index: LongInt;
  Output: LongInt;
  VbtChild: PIntelVbtChild;
begin
  Display := DisplayOf(Gpu);
  if not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Companion := FindPciDeviceNode(Gpu^.Pci^.Segment, Gpu^.Pci^.Bus, Gpu^.Pci^.Device, Gpu^.Pci^.FunctionNumber);
  Count := 0;
  if Companion <> nil then
  begin
    Child := Companion^.FirstChild;
    while (Child <> nil) and (Count <= High(Children)) do
    begin
      if Child^.Kind = NodeDevice then
      begin
        Children[Count] := Child;
        Inc(Count);
      end;
      Child := Child^.NextSibling;
    end;
  end;
  UnlockAmlInterpreter;
  Ordinal := 0;
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
  begin
    VbtChild := @Gpu^.Vbt.Children[Index];
    if VbtChild^.IsDisplayPort or VbtChild^.IsEdp then
    begin
      for Output := 0 to Display^.Count - 1 do
        if (Display^.Outputs[Output].DdiPort = VbtChild^.Port) and (Ordinal < Count) then
          { The namespace keeps the newest child first. }
          Display^.Outputs[Output].FirmwareNode := Children[Count - 1 - Ordinal];
      Inc(Ordinal);
    end;
    if VbtChild^.IsHdmi then
      Inc(Ordinal);
  end;
end;

{ --- Start, suspend, stop ------------------------------------------------------ }

procedure StartIntelTypecHotplug(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Index: LongInt;
begin
  Display := DisplayOf(Gpu);
  if (Display = nil) or Gpu^.TypecThreadStarted then
    Exit;
  InitializeEvent(Gpu^.TypecWakeup, EventKindSynchronization, False);
  InitializeEvent(Gpu^.TypecEnded, EventKindNotification, False);
  Gpu^.TypecThreadStarted := CreateSystemThread(@RunTypecThread, Gpu, DefaultThreadPriority, 'IntelTypec',
    False) <> nil;
  if not Gpu^.TypecThreadStarted then
  begin
    Log('the Type-C hotplug thread could not start: no Type-C hotplug');
    Exit;
  end;
  AssignFirmwareNodes(Gpu);
  for Index := 0 to Display^.Count - 1 do
    if Display^.Outputs[Index].FirmwareNode <> nil then
      Display^.Outputs[Index].OobRegistered := RegisterConnectorHotplug(Display^.Outputs[Index].FirmwareNode,
        @HandleOobHotplug, @Display^.Outputs[Index]);
  if Gpu^.InterruptsConnected then
    SetUpHotplugInterrupts(Gpu);
  SignalEvent(Gpu^.TypecWakeup);
end;

procedure SuspendIntelTypec(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Index: LongInt;
  Output: PTypecOutput;
begin
  Display := DisplayOf(Gpu);
  if Display = nil then
    Exit;
  { The detection under way finishes first; the pulses wait. }
  Display^.Blocked := True;
  AcquireMutex(Display^.Lock);
  for Index := 0 to Display^.Count - 1 do
  begin
    Output := @Display^.Outputs[Index];
    { intel_dp_mst_suspend, then intel_tc_port_suspend. }
    if Output^.IsMst then
    begin
      IntelTcPortLock(@Output^.Tc, 1);
      DpMstSuspend(Output^.Manager);
      IntelTcPortUnlock(@Output^.Tc);
    end;
    IntelTcPortSuspend(@Output^.Tc);
    Output^.DisconnectAt := 0;
    Output^.LinkResetAt := 0;
  end;
  ReleaseMutex(Display^.Lock);
end;

procedure ResumeIntelTypec(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Index: LongInt;
  Output: PTypecOutput;
  Failed: array[0..MaximumTcPorts - 1] of Boolean;
begin
  Display := DisplayOf(Gpu);
  if Display = nil then
    Exit;
  AcquireMutex(Display^.Lock);
  for Index := 0 to Display^.Count - 1 do
  begin
    Output := @Display^.Outputs[Index];
    Failed[Index] := False;
    { intel_dp_mst_resume: MST off when the hub is gone. }
    if Output^.IsMst then
    begin
      IntelTcPortLock(@Output^.Tc, 1);
      if DpMstResume(Output^.Manager) <> 0 then
      begin
        Output^.IsMst := False;
        DpMstSetMst(Output^.Manager, False);
        Failed[Index] := True;
      end;
      SyncMstConnectors(Output);
      IntelTcPortUnlock(@Output^.Tc);
      if Output^.Tc.DisconnectPending then
        Output^.DisconnectAt := ClockNanoseconds + QWord(TcDisconnectDelayMilliseconds) * NanosecondsPerMillisecond;
    end;
  end;
  ReleaseMutex(Display^.Lock);
  for Index := 0 to Display^.Count - 1 do
    if Failed[Index] then
      Log('resume: an MST hub is gone (undocked during the suspend?): MST off on its port');
  if Gpu^.InterruptsConnected and Gpu^.TypecThreadStarted then
    SetUpHotplugInterrupts(Gpu);
  { Every port detected again (the resume's intel_hpd_init and poll). }
  for Index := 0 to Display^.Count - 1 do
    AtomicOr(Gpu^.PendingTypecLong, LongWord(1) shl Display^.Outputs[Index].Tc.TcPort);
  AtomicOr(Gpu^.PendingTypecPins, PortMask(Display));
  Display^.Blocked := False;
  if Gpu^.TypecThreadStarted then
    SignalEvent(Gpu^.TypecWakeup);
end;

procedure StopIntelTypec(Gpu: PIntelGpu);
var
  Display: PTypecDisplay;
  Index: LongInt;
begin
  Display := DisplayOf(Gpu);
  if Display = nil then
    Exit;
  for Index := 0 to Display^.Count - 1 do
    if Display^.Outputs[Index].OobRegistered then
    begin
      UnregisterConnectorHotplug(@Display^.Outputs[Index]);
      Display^.Outputs[Index].OobRegistered := False;
    end;
  if Gpu^.TypecThreadStarted then
  begin
    SignalEvent(Gpu^.TypecWakeup);
    WaitForEventWithOptions(Gpu^.TypecEnded, 2000, False);
  end;
end;

end.
