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
  The MST topology's atomic state, translated from Linux 7.3.7's
  drm_dp_mst_topology.c (MIT): a commit's payloads (one a port: its PBN,
  time slots and VCPI) with drm_dp_atomic_find_time_slots and
  drm_dp_atomic_release_time_slots, and drm_dp_mst_atomic_check_mgr:
  the bandwidth of every branch and port on the path (a port's PBN
  within its full_pbn, a branch's the sum of its ports'), then the
  payload limits (the time slots within the link's, at most
  max_payloads payloads) with the VCPIs assigned.

  A state starts from the manager's committed payloads
  (DpMstBeginAtomicState); the commit gives its payloads to the manager
  (DpMstAllocatePayload, the parts and the ACT). Plain Pascal; make
  dp-mst-test checks it against Linux's rules on a model hub.
}
unit Graphics.DpMstAtomic;

{$mode objfpc}

interface

uses
  Graphics.DpMstMessages,
  Graphics.DpMstTopology;

const
  DpMstErrorNoSpace = -28;

type
  { drm_dp_mst_atomic_payload. }
  TDpMstAtomicPayload = record
    InUse: Boolean;
    Branch: LongInt;
    PortNumber: Byte;
    Pbn: LongInt;
    TimeSlots: LongInt;
    Vcpi: Byte;
    Delete: Boolean;
  end;
  PDpMstAtomicPayload = ^TDpMstAtomicPayload;

  { drm_dp_mst_topology_state. }
  TDpMstAtomicState = record
    Payloads: array[0..DpMstMaximumPayloads - 1] of TDpMstAtomicPayload;
    PayloadMask: LongWord;
    { 20.12 fixed point, drm_dp_get_vc_payload_bw. }
    PbnDivider: LongWord;
    TotalSlots: LongInt;
    StartSlot: LongInt;
    PendingCrtcMask: LongWord;
  end;
  PDpMstAtomicState = ^TDpMstAtomicState;

{ The state as the manager has it committed. }
procedure DpMstBeginAtomicState(Manager: PDpMstManager; out State: TDpMstAtomicState);
{ drm_dp_mst_update_slots and the PBN divider for the link (as
  intel_dp_mtp_tu_compute_config sets them). }
procedure DpMstAtomicSetLink(var State: TDpMstAtomicState; LinkRate, LaneCount: LongInt;
  LinkEncodingCapability: Byte);
function DpMstAtomicPayloadOf(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte): PDpMstAtomicPayload;
{ drm_dp_atomic_find_time_slots: the slots for Pbn on the port (its
  payload added or changed), or a negative error. }
function DpMstAtomicFindTimeSlots(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte; Crtc: LongInt;
  Pbn: LongInt): LongInt;
{ drm_dp_atomic_release_time_slots: OldCrtc the connector's CRTC before
  (-1 none), NewCrtc after; NeedsModeset and Changed (mode_changed or
  connectors_changed) the new CRTC state's. }
function DpMstAtomicReleaseTimeSlots(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte;
  OldCrtc, NewCrtc: LongInt; NeedsModeset, Changed: Boolean): LongInt;
{ drm_dp_mst_atomic_check_mgr: 0, or -ENOSPC / -EINVAL with the failing
  port (FailingBranch -1 when none was named). }
function DpMstAtomicCheck(Manager: PDpMstManager; var State: TDpMstAtomicState; MaximumPayloads: LongInt;
  out FailingBranch: LongInt; out FailingPort: Byte): LongInt;
{ drm_dp_mst_port_downstream_of_branch. }
function DpMstPortDownstreamOf(Manager: PDpMstManager; PortBranch, Branch: LongInt): Boolean;

implementation

uses
  Runtime.Memory;

procedure DpMstBeginAtomicState(Manager: PDpMstManager; out State: TDpMstAtomicState);
var
  Index: LongInt;
begin
  ZeroMemory(@State, SizeOf(State));
  State.PbnDivider := Manager^.PbnDivider;
  State.TotalSlots := Manager^.TotalSlots;
  State.StartSlot := Manager^.StartSlot;
  for Index := 0 to DpMstMaximumPayloads - 1 do
    if Manager^.Payloads[Index].InUse then
    begin
      State.Payloads[Index].InUse := True;
      State.Payloads[Index].Branch := Manager^.Payloads[Index].Branch;
      State.Payloads[Index].PortNumber := Manager^.Payloads[Index].PortNumber;
      State.Payloads[Index].Pbn := Manager^.Payloads[Index].Pbn;
      State.Payloads[Index].TimeSlots := Manager^.Payloads[Index].TimeSlots;
      State.Payloads[Index].Vcpi := Manager^.Payloads[Index].Vcpi;
      if Manager^.Payloads[Index].Vcpi > 0 then
        State.PayloadMask := State.PayloadMask or (LongWord(1) shl (Manager^.Payloads[Index].Vcpi - 1));
    end;
end;

procedure DpMstAtomicSetLink(var State: TDpMstAtomicState; LinkRate, LaneCount: LongInt;
  LinkEncodingCapability: Byte);
begin
  State.PbnDivider := DpVcPayloadBandwidth(LinkRate, LaneCount);
  DpMstUpdateSlots(LinkEncodingCapability, State.TotalSlots, State.StartSlot);
end;

function DpMstAtomicPayloadOf(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte): PDpMstAtomicPayload;
var
  Index: LongInt;
begin
  for Index := 0 to DpMstMaximumPayloads - 1 do
    if State.Payloads[Index].InUse and (State.Payloads[Index].Branch = Branch) and
       (State.Payloads[Index].PortNumber = PortNumber) then
      Exit(@State.Payloads[Index]);
  Result := nil;
end;

function DpMstAtomicFindTimeSlots(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte; Crtc: LongInt;
  Pbn: LongInt): LongInt;
var
  Payload: PDpMstAtomicPayload;
  Index: LongInt;
begin
  if Crtc >= 0 then
    State.PendingCrtcMask := State.PendingCrtcMask or (LongWord(1) shl Crtc);
  Payload := DpMstAtomicPayloadOf(State, Branch, PortNumber);
  { Releasing and allocating one port's slots in one state is an error. }
  if (Payload <> nil) and Payload^.Delete then
    Exit(DpMstErrorInvalid);
  if State.PbnDivider = 0 then
    Exit(DpMstErrorInvalid);
  Result := DpTimeSlotsForPbn(Pbn, State.PbnDivider);
  if Payload = nil then
  begin
    for Index := 0 to DpMstMaximumPayloads - 1 do
      if not State.Payloads[Index].InUse then
      begin
        Payload := @State.Payloads[Index];
        Break;
      end;
    if Payload = nil then
      Exit(DpMstErrorNoMemory);
    ZeroMemory(Payload, SizeOf(Payload^));
    Payload^.InUse := True;
    Payload^.Branch := Branch;
    Payload^.PortNumber := PortNumber;
  end;
  Payload^.TimeSlots := Result;
  Payload^.Pbn := Pbn;
end;

function DpMstAtomicReleaseTimeSlots(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte;
  OldCrtc, NewCrtc: LongInt; NeedsModeset, Changed: Boolean): LongInt;
var
  Payload: PDpMstAtomicPayload;
  UpdatePayload: Boolean;
begin
  Result := 0;
  if OldCrtc < 0 then
    Exit;
  UpdatePayload := True;
  if NewCrtc >= 0 then
  begin
    { No modeset, no payload change. }
    if not NeedsModeset then
      Exit;
    if not Changed then
      UpdatePayload := False;
  end;
  State.PendingCrtcMask := State.PendingCrtcMask or (LongWord(1) shl OldCrtc);
  if not UpdatePayload then
    Exit;
  Payload := DpMstAtomicPayloadOf(State, Branch, PortNumber);
  if Payload = nil then
    Exit(DpMstErrorInvalid);
  if NewCrtc >= 0 then
    Exit;
  if not Payload^.Delete then
  begin
    Payload^.Pbn := 0;
    Payload^.Delete := True;
    if Payload^.Vcpi > 0 then
      State.PayloadMask := State.PayloadMask and not (LongWord(1) shl (Payload^.Vcpi - 1));
  end;
end;

function DpMstPortDownstreamOf(Manager: PDpMstManager; PortBranch, Branch: LongInt): Boolean;
var
  Current: LongInt;
begin
  Current := PortBranch;
  while Current <> DpMstNoBranch do
  begin
    if Current = Branch then
      Exit(True);
    if not Manager^.Branches[Current].InUse then
      Exit(False);
    Current := Manager^.Branches[Current].ParentBranch;
  end;
  Result := False;
end;

function CheckPortLimit(Manager: PDpMstManager; var State: TDpMstAtomicState; Branch: LongInt; Port: PDpMstPort;
  var FailingBranch: LongInt; var FailingPort: Byte): LongInt; forward;

{ drm_dp_mst_atomic_check_mstb_bw_limit. }
function CheckBranchLimit(Manager: PDpMstManager; var State: TDpMstAtomicState; Branch: LongInt;
  var FailingBranch: LongInt; var FailingPort: Byte): LongInt;
var
  Index: LongInt;
  Found: Boolean;
  Used: LongInt;
begin
  Result := 0;
  { Skipped unless a payload in the state is downstream of it. }
  Found := False;
  for Index := 0 to DpMstMaximumPayloads - 1 do
    if State.Payloads[Index].InUse and (State.Payloads[Index].Pbn <> 0) and
       DpMstPortDownstreamOf(Manager, State.Payloads[Index].Branch, Branch) then
    begin
      Found := True;
      Break;
    end;
  if not Found then
    Exit;
  for Index := 0 to DpMstMaximumPorts - 1 do
    if Manager^.Branches[Branch].Ports[Index].InUse then
    begin
      Used := CheckPortLimit(Manager, State, Branch, @Manager^.Branches[Branch].Ports[Index], FailingBranch,
        FailingPort);
      if Used < 0 then
        Exit(Used);
      Inc(Result, Used);
    end;
end;

{ drm_dp_mst_atomic_check_port_bw_limit. }
function CheckPortLimit(Manager: PDpMstManager; var State: TDpMstAtomicState; Branch: LongInt; Port: PDpMstPort;
  var FailingBranch: LongInt; var FailingPort: Byte): LongInt;
var
  Payload: PDpMstAtomicPayload;
begin
  if Port^.PeerDeviceType = DpPeerDeviceNone then
    Exit(0);
  if DpIsEndDevice(Port^.PeerDeviceType, Port^.MessageCapable) then
  begin
    Payload := DpMstAtomicPayloadOf(State, Branch, Port^.PortNumber);
    if Payload = nil then
      Exit(0);
    { The sink dropped HPD while the branch still reports it. }
    if Port^.FullPbn = 0 then
    begin
      FailingBranch := Branch;
      FailingPort := Port^.PortNumber;
      Exit(DpMstErrorInvalid);
    end;
    Result := Payload^.Pbn;
  end
  else
  begin
    if Port^.Branch = DpMstNoBranch then
      Exit(0);
    Result := CheckBranchLimit(Manager, State, Port^.Branch, FailingBranch, FailingPort);
    if Result <= 0 then
      Exit;
  end;
  if Result > Port^.FullPbn then
  begin
    FailingBranch := Branch;
    FailingPort := Port^.PortNumber;
    Result := DpMstErrorNoSpace;
  end;
end;

{ drm_dp_mst_atomic_check_payload_alloc_limits. }
function CheckPayloadLimits(var State: TDpMstAtomicState; MaximumPayloads: LongInt): LongInt;
var
  Index: LongInt;
  Available: LongInt;
  Count: LongInt;
  Vcpi: LongInt;
begin
  Available := State.TotalSlots;
  Count := 0;
  for Index := 0 to DpMstMaximumPayloads - 1 do
  begin
    if not State.Payloads[Index].InUse or State.Payloads[Index].Delete then
      Continue;
    Dec(Available, State.Payloads[Index].TimeSlots);
    if Available < 0 then
      Exit(DpMstErrorNoSpace);
    Inc(Count);
    if Count > MaximumPayloads then
      Exit(DpMstErrorInvalid);
    if State.Payloads[Index].Vcpi = 0 then
    begin
      { ffz(payload_mask) + 1. }
      Vcpi := 0;
      while (Vcpi < 32) and ((State.PayloadMask and (LongWord(1) shl Vcpi)) <> 0) do
        Inc(Vcpi);
      State.Payloads[Index].Vcpi := Vcpi + 1;
      State.PayloadMask := State.PayloadMask or (LongWord(1) shl Vcpi);
    end;
  end;
  if Count = 0 then
    State.PbnDivider := 0;
  Result := 0;
end;

function DpMstAtomicCheck(Manager: PDpMstManager; var State: TDpMstAtomicState; MaximumPayloads: LongInt;
  out FailingBranch: LongInt; out FailingPort: Byte): LongInt;
begin
  FailingBranch := DpMstNoBranch;
  FailingPort := 0;
  if not Manager^.MstState or not Manager^.Branches[0].InUse then
    Exit(0);
  Result := CheckBranchLimit(Manager, State, 0, FailingBranch, FailingPort);
  if Result < 0 then
    Exit;
  Result := CheckPayloadLimits(State, MaximumPayloads);
end;

end.
