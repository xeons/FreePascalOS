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
  A USB4 domain as its connection manager keeps it: the host interface
  and its control channel, the routers (Usb4.Topology), the tunnels,
  which devices may have PCIe, and what the domain shows the system
  (Usb4.Report). Only the domain's own thread changes it.

  The tunnel policy and the approvals come from outside (the settings
  service, the usb4 command, the Control Panel) through
  SetUsb4TunnelPolicy and ApproveUsb4Device; they are noted here and
  the domains' threads act on them.
}
unit Usb4.Domains;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Usb4.Routes,
  Usb4.Access,
  Usb4.Topology,
  Usb4.Tunnels,
  Usb4.Drom,
  Usb4.ControlChannel,
  Usb4.FirmwareHandover,
  Usb4.Report,
  Kernel.Events,
  Drivers.Usb4HostInterface;

const
  Usb4MaximumTunnels = Usb4ReportTunnels;
  Usb4MaximumDomains = Usb4ReportDomains;

type
  TUsb4Domain = record
    Index: Integer;
    State: LongWord;
    StatusText: PChar;
    Host: PUsb4HostInterface;
    Channel: TUsb4ControlChannel;
    Access: TUsb4Access;
    Handover: TUsb4Handover;
    Topology: TUsb4Topology;
    TunnelUsed: array[0..Usb4MaximumTunnels - 1] of Boolean;
    Tunnels: array[0..Usb4MaximumTunnels - 1] of TUsb4Tunnel;
    { Per router slot: its PCIe tunnel may be set up (approved, or the
      policy is Always). }
    Approved: array[0..Usb4MaximumRouters - 1] of Boolean;
    { A PCIe tunnel came up: the hot plug ports are rescanned until its
      link shows (Io.PciHotplug), from PcieRescanSince on. }
    PcieRescanDue: Boolean;
    PcieRescanSince: QWord;
    PcieFunctionsFound: Integer;
    { The policy this domain last acted on. }
    PolicySeen: LongWord;
    { Its host interface's driver stops: the thread takes the domain
      down and signals Ended (docs/architecture/stop-and-start.md). }
    Stopping: Boolean;
    Ended: TEvent;
    DromImage: array[0..DromMaximumBytes - 1] of Byte;
    Report: TUsb4DomainReport;
  end;
  PUsb4Domain = ^TUsb4Domain;

var
  Usb4Domains: array[0..Usb4MaximumDomains - 1] of PUsb4Domain;
  Usb4DomainCount: Integer;

procedure InitializeUsb4Domains;
{ The policy in effect (the kernel option usb4tunnels= wins). }
function Usb4TunnelPolicy: LongWord;
{ From the settings service or the user (root): ErrorNone, or
  ErrorInvalidArgument. }
function SetUsb4TunnelPolicy(Value: QWord): LongInt;
{ Uid 0: every device connected now. ErrorNotFound when no domain has
  it. }
function ApproveUsb4Device(Uid: QWord): LongInt;
{ Approvals asked since the last call, for Domain's thread: UIDs, 0 for
  "all". Returns how many. }
function TakeUsb4Approvals(var Uids: array of QWord): Integer;
procedure WakeUsb4Domains;
{ Io.BuiltinDrivers: the tunnel policy and approvals as the platform's
  USB4 controls (Power.PlatformProviders, CallSetPlatformControl). }
procedure RegisterUsb4PlatformControls;

{ The domain's state into Usb4.Report. }
procedure PublishDomain(var Domain: TUsb4Domain);
function FindTunnelSlot(var Domain: TUsb4Domain): Integer;
{ How many PCIe tunnels the domain has up. }
function PcieTunnelCount(constref Domain: TUsb4Domain): Integer;

{ The log: "usb4: <text>" and with the router's route first. }
procedure SayDomain(var Domain: TUsb4Domain; Text: PChar);
procedure SayRouter(var Domain: TUsb4Domain; Router: Integer; Text: PChar);
procedure SayRouterResult(var Domain: TUsb4Domain; Router: Integer; Text: PChar; Outcome: TUsb4Result);

implementation

uses
  Runtime.Memory,
  Usb4.Registers,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Options,
  Debug.Output,
  Power.PlatformProviders;

const
  ApprovalCapacity = 8;
  PolicyOption = 'usb4tunnels';

var
  Policy: LongWord = Usb4TunnelPolicyAsk;
  PolicyFromOption: Boolean;
  ApprovalLock: TSpinLock;
  Approvals: array[0..ApprovalCapacity - 1] of QWord;
  ApprovalCount: Integer;

function TextIs(A, B: PChar): Boolean;
var
  Index: Integer;
begin
  Index := 0;
  while (A[Index] <> #0) and (A[Index] = B[Index]) do
    Inc(Index);
  Result := A[Index] = B[Index];
end;

procedure InitializeUsb4Domains;
var
  Value: array[0..15] of Char;
begin
  InitializeSpinLock(ApprovalLock);
  ApprovalCount := 0;
  Usb4DomainCount := 0;
  PolicyFromOption := False;
  if GetKernelOptionValue(PolicyOption, @Value[0], SizeOf(Value)) then
  begin
    PolicyFromOption := True;
    if TextIs(@Value[0], 'never') then
      Policy := Usb4TunnelPolicyNever
    else if TextIs(@Value[0], 'always') then
      Policy := Usb4TunnelPolicyAlways
    else
      Policy := Usb4TunnelPolicyAsk;
  end;
end;

function Usb4TunnelPolicy: LongWord;
begin
  Result := Policy;
end;

procedure WakeUsb4Domains;
var
  Index: Integer;
begin
  for Index := 0 to Usb4DomainCount - 1 do
    if (Usb4Domains[Index] <> nil) and (Usb4Domains[Index]^.Host <> nil) then
      SignalEvent(Usb4Domains[Index]^.Host^.Activity);
end;

function SetUsb4TunnelPolicy(Value: QWord): LongInt;
begin
  if Value > Usb4TunnelPolicyAlways then
    Exit(ErrorInvalidArgument);
  { The kernel option was given on purpose at boot. }
  if not PolicyFromOption then
    Policy := LongWord(Value);
  WakeUsb4Domains;
  Result := ErrorNone;
end;

function KnownUid(Uid: QWord): Boolean;
var
  Domain: Integer;
  Router: Integer;
begin
  for Domain := 0 to Usb4DomainCount - 1 do
    if Usb4Domains[Domain] <> nil then
      for Router := 1 to Usb4MaximumRouters - 1 do
        if (Usb4Domains[Domain]^.Topology.Routers[Router].State <> RouterUnused) and
           (Usb4Domains[Domain]^.Topology.Routers[Router].Uid = Uid) then
          Exit(True);
  Result := False;
end;

function ApproveUsb4Device(Uid: QWord): LongInt;
var
  Previous: TPriorityLevel;
begin
  if (Uid <> 0) and not KnownUid(Uid) then
    Exit(ErrorNotFound);
  Previous := AcquireSpinLock(ApprovalLock);
  if ApprovalCount < ApprovalCapacity then
  begin
    Approvals[ApprovalCount] := Uid;
    Inc(ApprovalCount);
  end;
  ReleaseSpinLock(ApprovalLock, Previous);
  WakeUsb4Domains;
  Result := ErrorNone;
end;

function TakeUsb4Approvals(var Uids: array of QWord): Integer;
var
  Previous: TPriorityLevel;
  Index: Integer;
begin
  Result := 0;
  Previous := AcquireSpinLock(ApprovalLock);
  for Index := 0 to ApprovalCount - 1 do
    if Result <= High(Uids) then
    begin
      Uids[Result] := Approvals[Index];
      Inc(Result);
    end;
  ApprovalCount := 0;
  ReleaseSpinLock(ApprovalLock, Previous);
end;

function FindTunnelSlot(var Domain: TUsb4Domain): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Usb4MaximumTunnels - 1 do
    if not Domain.TunnelUsed[Index] then
      Exit(Index);
  Result := -1;
end;

{ --- Publishing --------------------------------------------------------- }

function HandoverCode(Value: TUsb4HandoverResult): LongWord;
begin
  case Value of
    HandoverNoAcpi: Result := Usb4HandoverNoAcpi;
    HandoverNoOsc: Result := Usb4HandoverNoOsc;
    HandoverPlatformRefused: Result := Usb4HandoverRefused;
    HandoverUsb4OscFailed: Result := Usb4HandoverUsb4OscFailed;
  else
    Result := Usb4HandoverGranted;
  end;
end;

function TunnelKindCode(Kind: TUsb4TunnelKind): LongWord;
begin
  case Kind of
    TunnelPcie: Result := Usb4TunnelPcie;
    TunnelUsb3: Result := Usb4TunnelUsb3;
  else
    Result := Usb4TunnelDisplayPort;
  end;
end;

function TunnelStateCode(State: TUsb4TunnelState): LongWord;
begin
  case State of
    TunnelPlanned: Result := Usb4TunnelPlanned;
    TunnelWaitingForDisplay: Result := Usb4TunnelWaitingForDisplay;
    TunnelActive: Result := Usb4TunnelActive;
    TunnelFailed: Result := Usb4TunnelFailed;
  else
    Result := Usb4TunnelInactive;
  end;
end;

procedure PublishDomain(var Domain: TUsb4Domain);
var
  Report: PUsb4DomainReport;
  Index: Integer;
  Router: PUsb4Router;
  Item: ^TAbiUsb4Router;
  TunnelItem: ^TAbiUsb4Tunnel;
  Tunnel: PUsb4Tunnel;
  Down: Integer;
  Up: Integer;
begin
  Report := @Domain.Report;
  ZeroMemory(Report, SizeOf(TUsb4DomainReport));
  Report^.Domain.Domain := Domain.Index;
  Report^.Domain.State := Domain.State;
  if Domain.Host <> nil then
  begin
    Report^.Domain.PciSegment := Domain.Host^.Pci^.Segment;
    Report^.Domain.PciBus := Domain.Host^.Pci^.Bus;
    Report^.Domain.PciDevice := Domain.Host^.Pci^.Device;
    Report^.Domain.PciFunction := Domain.Host^.Pci^.FunctionNumber;
    Report^.Domain.VendorId := Domain.Host^.Pci^.VendorId;
    Report^.Domain.DeviceId := Domain.Host^.Pci^.DeviceId;
    Report^.Domain.InterfaceVersion := Domain.Host^.Version;
    Report^.Domain.HopCount := Domain.Host^.HopCount;
    Report^.Domain.RingSize := Usb4RingSize;
    Report^.Domain.FrameBytes := Usb4FrameBufferBytes;
    Report^.Domain.Interrupts := Domain.Host^.Interrupts;
    Report^.Domain.FramesSent := Domain.Host^.FramesSent;
    Report^.Domain.FramesReceived := Domain.Host^.FramesReceived;
    Report^.Domain.FramesDamaged := Domain.Host^.FramesDamaged;
    CopyReportText(Report^.Domain.InterruptKind, Domain.Host^.InterruptKind);
    if Domain.Host^.Vendor = HostVendorIntelForcePower then
    begin
      if Domain.Host^.PowerOk then
        CopyReportText(Report^.Domain.PowerText, 'D0, force power, firmware ready')
      else
        CopyReportText(Report^.Domain.PowerText, 'D0, force power, firmware not ready');
    end
    else
      CopyReportText(Report^.Domain.PowerText, 'D0');
  end;
  Report^.Domain.Handover := HandoverCode(Domain.Handover.Result);
  Report^.Domain.GrantedControls := Domain.Handover.Granted;
  Report^.Domain.Policy := Usb4TunnelPolicy;
  Report^.Domain.Requests := Domain.Channel.Requests;
  Report^.Domain.Retries := Domain.Channel.Retries;
  Report^.Domain.Failures := Domain.Channel.Failures;
  CopyReportText(Report^.Domain.StatusText, Domain.StatusText);

  for Index := 0 to Usb4MaximumRouters - 1 do
  begin
    Router := @Domain.Topology.Routers[Index];
    if (Router^.State = RouterUnused) or (Router^.State = RouterUnplugged) or
       (Report^.RouterCount >= Usb4ReportRouters) then
      Continue;
    Item := @Report^.Routers[Report^.RouterCount];
    Inc(Report^.RouterCount);
    Item^.Domain := Domain.Index;
    Item^.Depth := Router^.Depth;
    Item^.Route := Router^.Route;
    Item^.Uid := Router^.Uid;
    Item^.VendorId := Router^.VendorId;
    Item^.DeviceId := Router^.DeviceId;
    Item^.Usb4Version := Router^.Usb4Version;
    Item^.LinkGeneration := Router^.LinkGeneration;
    Item^.LinkLanes := Router^.LinkLanes;
    Item^.LinkGigabitsPerLane := Router^.LinkGigabitsPerLane;
    Item^.UpstreamAdapter := Router^.UpstreamAdapter;
    Item^.AdapterCount := Router^.MaxAdapter;
    Item^.PcieApproved := Ord(Domain.Approved[Index] or (Usb4TunnelPolicy = Usb4TunnelPolicyAlways));
    { Waiting: policy Ask, a PCIe upstream adapter, not approved, and
      the firmware handed PCIe tunnels over. }
    Item^.PciePending := Ord((Index > 0) and (Item^.PcieApproved = 0) and
      (Usb4TunnelPolicy = Usb4TunnelPolicyAsk) and (FindAdapterOfType(Router^, AdapterTypePcieUp, 1) <> 0) and
      ((Domain.Handover.Result <> HandoverGranted) or ((Domain.Handover.Granted and Usb4ControlPcie) <> 0)));
    Item^.DromVendorId := Router^.DromVendorId;
    Item^.DromProductId := Router^.DromProductId;
    CopyReportText(Item^.VendorName, @Router^.VendorName[0]);
    CopyReportText(Item^.DeviceName, @Router^.DeviceName[0]);
  end;

  for Index := 0 to Usb4MaximumTunnels - 1 do
  begin
    if not Domain.TunnelUsed[Index] or (Report^.TunnelCount >= Usb4ReportTunnels) then
      Continue;
    Tunnel := @Domain.Tunnels[Index];
    TunnelItem := @Report^.Tunnels[Report^.TunnelCount];
    Inc(Report^.TunnelCount);
    TunnelItem^.Domain := Domain.Index;
    TunnelItem^.Kind := TunnelKindCode(Tunnel^.Kind);
    TunnelItem^.State := TunnelStateCode(Tunnel^.State);
    TunnelItem^.SourceRoute := Domain.Topology.Routers[Tunnel^.SourceRouter].Route;
    TunnelItem^.SourceAdapter := Tunnel^.SourceAdapter;
    TunnelItem^.TargetRoute := Domain.Topology.Routers[Tunnel^.TargetRouter].Route;
    TunnelItem^.TargetAdapter := Tunnel^.TargetAdapter;
    TunnelBandwidth(Tunnel^, Down, Up);
    TunnelItem^.BandwidthDown := Down;
    TunnelItem^.BandwidthUp := Up;
    TunnelItem^.DpRate := Tunnel^.DpRate;
    TunnelItem^.DpLanes := Tunnel^.DpLanes;
    CopyReportText(TunnelItem^.Note, Tunnel^.FailedStep);
  end;
  Report^.Domain.RouterCount := Report^.RouterCount;
  Report^.Domain.TunnelCount := Report^.TunnelCount;
  PublishUsb4Domain(Domain.Index, Report^);
end;

{ --- Log ---------------------------------------------------------------- }

procedure WritePrefix(var Domain: TUsb4Domain);
begin
  DebugWriteTag('usb4');
  if Usb4DomainCount > 1 then
  begin
    DebugWrite('domain ');
    DebugWriteDecimal(Domain.Index);
    DebugWrite(': ');
  end;
end;

procedure SayDomain(var Domain: TUsb4Domain; Text: PChar);
begin
  DebugBeginMessage;
  WritePrefix(Domain);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure WriteRouterName(var Domain: TUsb4Domain; Router: Integer);
var
  Route: TUsb4Route;
begin
  Route := Domain.Topology.Routers[Router].Route;
  if Route = 0 then
    DebugWrite('host router')
  else
  begin
    DebugWrite('router ');
    DebugWriteHex(Route, 1);
  end;
end;

procedure SayRouter(var Domain: TUsb4Domain; Router: Integer; Text: PChar);
begin
  DebugBeginMessage;
  WritePrefix(Domain);
  WriteRouterName(Domain, Router);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayRouterResult(var Domain: TUsb4Domain; Router: Integer; Text: PChar; Outcome: TUsb4Result);
begin
  DebugBeginMessage;
  WritePrefix(Domain);
  WriteRouterName(Domain, Router);
  DebugWrite(': ');
  DebugWrite(Text);
  DebugWrite(': ');
  DebugWriteLine(Usb4ResultName(Outcome));
  DebugEndMessage;
end;

function PcieTunnelCount(constref Domain: TUsb4Domain): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Usb4MaximumTunnels - 1 do
    if Domain.TunnelUsed[Index] and (Domain.Tunnels[Index].Kind = TunnelPcie) then
      Inc(Result);
end;

procedure RegisterUsb4PlatformControls;
var
  Operations: TUsb4ControlOperations;
begin
  Operations.SetTunnelPolicy := @SetUsb4TunnelPolicy;
  Operations.ApproveDevice := @ApproveUsb4Device;
  RegisterUsb4Controls(Operations);
end;

end.
