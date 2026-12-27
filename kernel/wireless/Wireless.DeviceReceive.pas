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
  The data path's receiving side (Wireless.Devices): management frames
  and EAPOL queued for the wireless thread, data frames made Ethernet
  frames for the network stack at once (A-MSDU subframes, fragments,
  our access point's and the mesh's forwarding).
}
unit Wireless.DeviceReceive;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.NetworkAdapters,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices;

procedure QueueFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
{ Takes the oldest queued frame; False when none. For the thread. }
function TakeQueuedFrame(Device: PWirelessDevice; Frame: PQueuedFrame): Boolean;
procedure ReceiveData(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Clock,
  Wireless.EventQueues,
  Wireless.Replay,
  Wireless.Defragment,
  Wireless.ManagementProtection,
  Wireless.Frames,
  Wireless.MeshFrames,
  Wireless.DeviceTransmit,
  Wireless.DeviceProtection,
  Debug.Output;

const
  RefusalLogMilliseconds = 10000;

var
  RefusalLogged: QWord;

{ Where the access point's data dies, in the log at most every 10 s (the
  layer's counters have the rest). }
procedure ReportRefusal(Device: PWirelessDevice; Reason: PChar; Count: Int64);
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  if (RefusalLogged <> 0) and (Now - RefusalLogged < RefusalLogMilliseconds) then
    Exit;
  RefusalLogged := Now;
  DebugBeginMessage;
  DebugWriteTag('wireless');
  if Device^.Adapter <> nil then
    DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': data frame dropped: ');
  DebugWrite(Reason);
  DebugWrite(' (');
  DebugWriteDecimal(QWord(Count));
  DebugWriteLine(' so far)');
  DebugEndMessage;
end;

procedure QueueFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  PreviousLevel: TPriorityLevel;
  Slot: PQueuedFrame;
begin
  if (Length <= 0) or (Length > MaximumWirelessFrameBytes) then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.QueueLock);
  if Device^.QueueCount = ReceiveQueueCapacity then
  begin
    ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
    AtomicIncrement(Device^.QueueDrops);
    Exit;
  end;
  Slot := @Device^.Queue[(Device^.QueueFirst + Device^.QueueCount) mod ReceiveQueueCapacity];
  Slot^.Length := Length;
  Slot^.Info := Info;
  CopyMemory(@Slot^.Bytes[0], Frame, Length);
  Inc(Device^.QueueCount);
  ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
  WakeWirelessLayer;
end;

function TakeQueuedFrame(Device: PWirelessDevice; Frame: PQueuedFrame): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: PQueuedFrame;
begin
  Result := False;
  PreviousLevel := AcquireSpinLock(Device^.QueueLock);
  if Device^.QueueCount > 0 then
  begin
    Slot := @Device^.Queue[Device^.QueueFirst];
    Frame^.Length := Slot^.Length;
    Frame^.Info := Slot^.Info;
    CopyMemory(@Frame^.Bytes[0], @Slot^.Bytes[0], Slot^.Length);
    Device^.QueueFirst := (Device^.QueueFirst + 1) mod ReceiveQueueCapacity;
    Dec(Device^.QueueCount);
    Result := True;
  end;
  ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
end;

procedure HandOnEthernet(Context: Pointer; Ethernet: PByte; Length: Integer);
var
  Device: PWirelessDevice;
begin
  Device := PWirelessDevice(Context);
  NetworkFrameReceived(Device^.Adapter, Ethernet, Length);
end;

{ Whether a group frame of the mesh was seen already (and notes it). }
function MeshFrameSeen(Device: PWirelessDevice; const Source: TWirelessAddress; Sequence: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Device^.MeshSeen) do
    if (Device^.MeshSeen[Index].Sequence = Sequence) and AddressesEqual(Device^.MeshSeen[Index].Source, Source) then
      Exit(True);
  Device^.MeshSeen[Device^.MeshSeenNext].Source := Source;
  Device^.MeshSeen[Device^.MeshSeenNext].Sequence := Sequence;
  Device^.MeshSeenNext := (Device^.MeshSeenNext + 1) mod Length(Device^.MeshSeen);
  Result := False;
end;

{ A mesh data frame from a peer: ours to the stack; a group frame to the
  stack too and queued for the thread to forward. }
procedure ReceiveAsMesh(Device: PWirelessDevice; Frame: PByte; FrameLength: Integer; const Info: TWirelessReceiveInfo);
var
  Mesh: TMeshDataInfo;
  Station, EthernetLength: Integer;
  PreviousLevel: TPriorityLevel;
  Seen: Boolean;
begin
  if not ParseMeshData(Frame, FrameLength, Mesh) then
    Exit;
  Station := FindApStation(Device, Mesh.Transmitter);
  if (Station < 0) or not Device^.ApStations[Station].Authorized then
    Exit;
  Device^.ApStations[Station].SignalDbm := Info.SignalDbm;
  if Mesh.Group then
  begin
    if AddressesEqual(Mesh.Source, Device^.Address) then
      Exit;
    PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
    Seen := MeshFrameSeen(Device, Mesh.Source, Mesh.Sequence);
    ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
    if Seen then
      Exit;
    if Mesh.TimeToLive > 1 then
      QueueFrame(Device, Frame, FrameLength, Info);
  end
  else if not AddressesEqual(FrameAddress(Frame, 1)^, Device^.Address) or
    not AddressesEqual(Mesh.Destination, Device^.Address) then
    Exit;
  AtomicIncrement(Device^.FramesReceived);
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  EthernetLength := MeshDataToEthernet(Frame, FrameLength, Mesh, Device^.ReceiveScratch);
  if EthernetLength > 0 then
    HandOnEthernet(Device, Device^.ReceiveScratch, EthernetLength);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
end;

{ Our access point's data from a station (to the DS): EAPOL to the
  thread, the rest to the stack once its port is authorized. }
procedure ReceiveAsAccessPoint(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  Station: Integer;
  PreviousLevel: TPriorityLevel;
begin
  if IsMeshPoint(Device) then
  begin
    ReceiveAsMesh(Device, Frame, Length, Info);
    Exit;
  end;
  if not AddressesEqual(FrameAddress(Frame, 1)^, Device^.Address) then
    Exit;
  Station := FindApStation(Device, FrameAddress(Frame, 2)^);
  if (Station < 0) or not Device^.ApStations[Station].Associated then
    Exit;
  if (Info.Flags and ReceiveDecryptFailed) <> 0 then
  begin
    AtomicIncrement(Device^.DecryptFailures);
    Exit;
  end;
  Device^.ApStations[Station].SignalDbm := Info.SignalDbm;
  if DataEthernetType(Frame, Length, 0) = EthernetTypeEapol then
  begin
    QueueFrame(Device, Frame, Length, Info);
    Exit;
  end;
  if not Device^.ApStations[Station].Authorized then
    Exit;
  AtomicIncrement(Device^.FramesReceived);
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  DataToEthernet(Frame, Length, 0, 0, Device^.ReceiveScratch, @HandOnEthernet, Device);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
end;

{ The 802.1X port and the frames allowed through it, as mac80211's
  ieee80211_frame_allowed (net/mac80211/rx.c) has it: EAPOL only to our
  address or the PAE group address (01:80:C2:00:00:03), protected or not;
  then nothing else before the port is authorized, and no unprotected
  data once there is a key for it - the pairwise key for unicast, a group
  key for group-addressed frames (ieee80211_drop_unencrypted). }
procedure DeliverData(Device: PWirelessDevice; Frame: PByte; Length, SecurityHeader, Trailer: Integer;
  WasProtected: Boolean; const Info: TWirelessReceiveInfo);
const
  PaeGroupAddress: TWirelessAddress = ($01, $80, $C2, $00, $00, $03);
var
  Handed: Integer;
  EthernetType: Word;
  Destination: PWirelessAddress;
  KeyForIt: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  EthernetType := DataEthernetType(Frame, Length, SecurityHeader);
  { A station's frames come from the DS: the destination is address 1. }
  Destination := FrameAddress(Frame, 1);
  if EthernetType = EthernetTypeEapol then
  begin
    if not AddressesEqual(Destination^, Device^.Address) and not AddressesEqual(Destination^, PaeGroupAddress) then
    begin
      AtomicIncrement(Device^.EapolNotForUs);
      Exit;
    end;
    AtomicIncrement(Device^.EapolReceived);
    QueueFrame(Device, Frame, Length, Info);
    Exit;
  end;
  { 802.1X: nothing but EAPOL passes the port until it is authorized. }
  if not Device^.PortAuthorized then
  begin
    AtomicIncrement(Device^.DataBeforePort);
    Exit;
  end;
  if AddressIsGroup(Destination^) then
    KeyForIt := Device^.GroupKeyInstalled
  else
    KeyForIt := Device^.PairwiseKeyInstalled;
  if UnprotectedDataRefused(WasProtected, (Info.Flags and ReceiveDecrypted) <> 0, KeyForIt) then
  begin
    ReportRefusal(Device, 'unprotected with a key in place', AtomicIncrement(Device^.DataUnprotected));
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.ReceiveLock);
  Handed := DataToEthernet(Frame, Length, SecurityHeader, Trailer, Device^.ReceiveScratch, @HandOnEthernet, Device);
  ReleaseSpinLock(Device^.ReceiveLock, PreviousLevel);
  if Handed > 0 then
    AtomicIncrement(Device^.FramesReceived)
  else
    AtomicIncrement(Device^.DataUnparsed);
end;

{ A fragment: put together with the others of its frame
  (Wireless.Defragment, which refuses group-addressed ones as mac80211
  does); the whole frame, once complete, goes on without its security
  headers and MICs. }
procedure ReceiveFragment(Device: PWirelessDevice; Frame: PByte; Length, SecurityHeader, Trailer: Integer;
  const Info: TWirelessReceiveInfo);
var
  Fragment: TFragmentInfo;
  Whole: PByte;
  WholeLength, HeaderLength, KeyIndex: Integer;
  WholeProtected: Boolean;
  Verdict: TFragmentVerdict;
  PreviousLevel: TPriorityLevel;
begin
  Fragment.Protected := (FrameFlags(Frame) and FrameFlagProtected) <> 0;
  Fragment.HasPacketNumber := False;
  Fragment.PacketNumber := 0;
  if Fragment.Protected and (SecurityHeader > 0) then
  begin
    HeaderLength := FrameHeaderLength(Frame, Length);
    if (HeaderLength > 0) and (Length >= HeaderLength + SecurityHeader) then
      Fragment.HasPacketNumber := SecurityHeaderPacketNumber(Frame + HeaderLength, Fragment.PacketNumber, KeyIndex);
  end;
  Fragment.KeyGeneration := Device^.KeyGeneration;
  Fragment.SecurityHeaderBytes := SecurityHeader;
  Fragment.TrailerBytes := Trailer;
  PreviousLevel := AcquireSpinLock(Device^.FragmentLock);
  Verdict := Defragment(Device^.Fragments^, Frame, Length, Fragment, UptimeMilliseconds, Whole, WholeLength,
    WholeProtected);
  case Verdict of
    FragmentComplete:
      begin
        AtomicIncrement(Device^.FragmentsReassembled);
        DeliverData(Device, Whole, WholeLength, 0, 0, WholeProtected, Info);
      end;
    FragmentDropped: AtomicIncrement(Device^.FragmentsDropped);
  end;
  ReleaseSpinLock(Device^.FragmentLock, PreviousLevel);
end;

procedure ReceiveData(Device: PWirelessDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  SecurityHeader: Integer;
  Trailer: Integer;
begin
  if Device^.ApActive then
  begin
    ReceiveAsAccessPoint(Device, Frame, Length, Info);
    Exit;
  end;
  if not AddressesEqual(FrameAddress(Frame, 2)^, Device^.DataBssid) then
  begin
    AtomicIncrement(Device^.DataNotFromAccessPoint);
    Exit;
  end;
  { The access point may send message 1 of the 4-way handshake right
    behind its association response, before the thread has opened the
    data path: EAPOL from it is queued behind the response all the same
    (only unprotected; the path opens before anything is decrypted). }
  if not Device^.DataOpen then
  begin
    if ((FrameFlags(Frame) and FrameFlagProtected) = 0) and
      (DataEthernetType(Frame, Length, 0) = EthernetTypeEapol) then
    begin
      AtomicIncrement(Device^.EapolReceived);
      QueueFrame(Device, Frame, Length, Info);
    end
    else
      AtomicIncrement(Device^.DataBeforePort);
    Exit;
  end;
  if (Info.Flags and ReceiveDecryptFailed) <> 0 then
  begin
    ReportRefusal(Device, 'the hardware could not decrypt it', AtomicIncrement(Device^.DecryptFailures));
    Exit;
  end;
  SecurityHeader := 0;
  Trailer := 0;
  if ((FrameFlags(Frame) and FrameFlagProtected) <> 0) then
  begin
    if (Info.Flags and ReceiveDecrypted) = 0 then
    begin
      ReportRefusal(Device, 'protected and not decrypted', AtomicIncrement(Device^.DecryptFailures));
      Exit;
    end;
    if (Info.Flags and ReceiveSecurityHeaderPresent) <> 0 then
      SecurityHeader := CcmpHeaderBytes;
    if (Info.Flags and ReceiveMicPresent) <> 0 then
      Trailer := Info.MicBytes;
    if not PassesReplayCheck(Device, Frame, Length, Info) then
      Exit;
  end;
  Device^.LastSignal := Info.SignalDbm;
  if Info.Rate <> 0 then
    Device^.LastReceiveRate := Info.Rate;
  { Null functions (power save, keep-alive) carry nothing. }
  if (Frame[0] and $40) <> 0 then
    Exit;
  if IsFragment(Frame) then
  begin
    ReceiveFragment(Device, Frame, Length, SecurityHeader, Trailer, Info);
    Exit;
  end;
  DeliverData(Device, Frame, Length, SecurityHeader, Trailer, (FrameFlags(Frame) and FrameFlagProtected) <> 0, Info);
end;

end.
