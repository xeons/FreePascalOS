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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  What the firmware sends on its own (mvm/rxmq.c, ops.c's handlers), from
  the transport's deferred routine: received frames (REPLY_RX_MPDU_CMD
  with the iwl_rx_mpdu_desc of 64 bytes: length, the header's padding,
  the status - CRC, decryption -, the band, channel and energy), transmit
  status (the queue and the sequence number to reclaim up to), the end of
  a scan, missed beacons, command errors; and the hardware's causes
  (software error, hardware error, the radio switch, critical
  temperature).
}
unit IntelWireless.Receive;

{$mode objfpc}
{$pointermath on}

interface

{ The transport's handlers (Context: the PIntelDevice). }
procedure HandleFirmwarePacket(Context: Pointer; Group, Command: Byte; Sequence: Word; Payload: PByte;
  Length: Integer);
procedure HandleHardwareCauses(Context: Pointer; Causes: LongWord);
{ The capture's routine (TWirelessCaptureRoutine). Passive level. }
function IntelCapture(Context: Pointer; Action: LongWord; Buffer: PByte; Capacity: Integer): Integer;

implementation

uses
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  IntelWireless.Bytes,
  IntelWireless.Registers,
  IntelWireless.Commands,
  IntelWireless.Transport,
  IntelWireless.Errors,
  IntelWireless.Operation,
  IntelWireless.Regulatory,
  IntelWireless.BlockAck,
  IntelWireless.Worker,
  IntelWireless.AccessPoint,
  IntelWireless.AccessPointCommands,
  IntelWireless.ScanStatistics,
  IntelWireless.Notifications,
  IntelWireless.DeviceCommands,
  IntelWireless.FirmwareEvents,
  IntelWireless.ReceiveChecks,
  IntelWireless.TransmitRates,
  IntelWireless.MpduChecks,
  IntelWireless.Capture,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Debug.Output;

const
  { enum iwl_scan_ebs_status. }
  EbsStatusSuccess = 0;
  EbsStatusInactive = 3;

procedure Say(Device: PIntelDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWrite(Text);
end;

{ The frame's kind, counted (TAbiWirelessDriverCounters). }
procedure CountReceivedKind(Device: PIntelDevice; Frame: PByte);
begin
  case Frame[0] and $0C of
    $08:
      if (Frame[4] and 1) <> 0 then
        Inc(Device^.Counters.ReceivedGroupData)
      else
        Inc(Device^.Counters.ReceivedUnicastData);
    $00: Inc(Device^.Counters.ReceivedManagement);
  else
    Inc(Device^.Counters.ReceivedOther);
  end;
end;

{ iwl_mvm_rx_mpdu_mq (IntelWireless.ReceiveChecks): the CRC, the
  security status, the duplicate check and the A-MSDU bit, the padding
  after the header and the IV, the reorder buffer; then the layer. }
procedure ReceiveMpdu(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  FrameLength, HeaderLength: Integer;
  Status: LongWord;
  Frame: PByte;
  Info: TWirelessReceiveInfo;
  EnergyA, EnergyB: Byte;
  Checked: TMpduResult;
begin
  if (Length < ReceiveDescriptorBytes + 24) or (Device^.Wireless = nil) then
    Exit;
  Status := GetLong(Payload, DescriptorStatusOffset);
  if Device^.ScanRunning then
    CountScanFrame(Device^.ScanStatistics, Payload[ReceiveDescriptorBytes],
      ((Status and MpduStatusCrcOk) <> 0) and ((Status and MpduStatusOverrunOk) <> 0));
  FillChar(Info, SizeOf(Info), 0);
  case CheckReceivedMpdu(Payload, Length, Device^.Duplicates, @Device^.Bssid[0], Device^.StationAdded,
    @Device^.Scratch[0], Checked) of
    MpduBadCrc: Inc(Device^.Counters.DroppedBadCrc);
    MpduMalformed: Inc(Device^.Counters.DroppedMalformed);
    MpduBadMic: Inc(Device^.Counters.DroppedBadMic);
    MpduUnknownSecurity: Inc(Device^.Counters.DroppedUnknownSecurity);
    MpduDuplicate: Inc(Device^.Counters.DroppedDuplicate);
  end;
  if Checked.Received <> nil then
    CountReceivedKind(Device, Checked.Received);
  if Checked.NotDecrypted then
    Inc(Device^.Counters.NotDecrypted);
  if Checked.ReplayFlagged then
    Inc(Device^.Counters.ReplayFlagged);
  if Checked.AmsduSubframe then
    Inc(Device^.Counters.AmsduSubframes);
  if Checked.Frame = nil then
    Exit;
  Info.Flags := Checked.Flags;
  Frame := Checked.Frame;
  FrameLength := Checked.FrameLength;
  Info.Frequency := ReceivedFrequency(Payload[7], Payload[42], Device^.BandInReceive);
  if Device^.ScanRunning then
    CountScanBand(Device^.ScanStatistics, Frame[0], Info.Frequency);
  EnergyA := Payload[40];
  EnergyB := Payload[41];
  if (EnergyA = 0) or ((EnergyB <> 0) and (EnergyB < EnergyA)) then
    EnergyA := EnergyB;
  if EnergyA = 0 then
    Info.SignalDbm := -100
  else
    Info.SignalDbm := -LongInt(EnergyA);
  if AddressesEqual(PWirelessAddress(Frame + 16)^, Device^.Bssid) or
    AddressesEqual(PWirelessAddress(Frame + 10)^, Device^.Bssid) then
    Device^.LastSignal := Info.SignalDbm;
  { Block-ack requests from the access point are the driver's
    (IntelWireless.BlockAck); a protected one is decrypted, its CCMP
    header still there. }
  if (Frame[0] = $D0) and Device^.StationAdded and AddressesEqual(PWirelessAddress(Frame + 10)^, Device^.Bssid) then
  begin
    HeaderLength := 24;
    if (Info.Flags and ReceiveSecurityHeaderPresent) <> 0 then
      Inc(HeaderLength, 8);
    if (FrameLength > HeaderLength) and InterceptBlockAckAction(Device, Frame + HeaderLength,
      FrameLength - HeaderLength) then
      Exit;
  end;
  if ((Frame[0] and $0C) = $08) and ReorderReceivedMpdu(Device, Payload, Frame, FrameLength, Info) then
    Exit;
  WirelessFrameReceived(Device^.Wireless, Frame, FrameLength, Info);
end;

procedure SayScanStatistics(const Statistics: TScanStatistics);
begin
  DebugWrite(', heard ');
  DebugWriteDecimal(Statistics.Beacons);
  DebugWrite(' beacons, ');
  DebugWriteDecimal(Statistics.ProbeResponses);
  DebugWrite(' probe responses, ');
  DebugWriteDecimal(Statistics.OtherManagement);
  DebugWrite(' other management, ');
  DebugWriteDecimal(Statistics.Data);
  DebugWrite(' data, ');
  DebugWriteDecimal(Statistics.Bad);
  DebugWrite(' bad frames; beacons and probe responses on 2.4/5/6 GHz: ');
  DebugWriteDecimal(Statistics.ByBand[0]);
  DebugWrite('/');
  DebugWriteDecimal(Statistics.ByBand[1]);
  DebugWrite('/');
  DebugWriteDecimal(Statistics.ByBand[2]);
  DebugWrite('; ');
  DebugWriteDecimal(Statistics.ChannelsScanned);
  DebugWrite(' channels in ');
  DebugWriteDecimal(Statistics.Iterations);
  DebugWriteLine(' iterations');
end;

{ SCAN_ITERATION_COMPLETE_UMAC: counted, and told for the first scans. }
procedure ScanIterationComplete(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Iteration: TScanIteration;
begin
  if not DecodeScanIteration(Payload, Length, Iteration) then
    Exit;
  CountScanIteration(Device^.ScanStatistics, Iteration);
end;

{ SCAN_COMPLETE_UMAC (iwl_mvm_rx_umac_scan_complete_notif): the scan of
  this uid ended (status 1) or was aborted. The first part of a scan
  with a 6 GHz part to follow: the worker sends that; the layer hears of
  the end after it. A notification for an earlier scan (one stopped
  before the firmware answered) is let go. }
procedure ScanComplete(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Complete: TScanComplete;
  Aborted: Boolean;
begin
  if not DecodeScanComplete(Payload, Length, Complete) then
    Exit;
  if not Device^.ScanRunning or (Complete.Uid <> Device^.ScanUid) then
  begin
    if ScanSendLogged(Device) then
    begin
      Say(Device, 'scan ');
      DebugWriteDecimal(Complete.Uid);
      DebugWriteLine(' ended after it was stopped');
      DebugEndMessage;
    end;
    Exit;
  end;
  Device^.ScanRunning := False;
  { last_ebs_successful: EBS succeeded or was not used (inactive). }
  Device^.EbsFailed := (Complete.EbsStatus <> EbsStatusSuccess) and (Complete.EbsStatus <> EbsStatusInactive);
  Aborted := Complete.Status <> ScanStatusCompleted;
  if ScanSendLogged(Device) then
  begin
    Say(Device, 'scan ');
    DebugWriteDecimal(Complete.Uid);
    if Aborted then
    begin
      DebugWrite(' ended with status ');
      DebugWriteDecimal(Complete.Status);
    end
    else
      DebugWrite(' complete');
    DebugWrite(' (EBS ');
    DebugWriteDecimal(Complete.EbsStatus);
    DebugWrite(')');
    SayScanStatistics(Device^.ScanStatistics);
    DebugEndMessage;
  end;
  if Device^.SixGhzPending and not Aborted then
    QueueIntelWork(Device, WorkScan)
  else
  begin
    Device^.SixGhzPending := False;
    if Device^.Wireless <> nil then
      WirelessScanFinished(Device^.Wireless, Aborted);
  end;
end;

{ A frame sent alone (iwl_mvm_rx_tx_cmd_single): TX_STATUS_SUCCESS or
  DIRECT_DONE is an acknowledgement (or no need of one), the rest a
  failure; an aggregate's frames are told by BA_NOTIF. }
function TransmitSucceeded(Status: Word): Boolean;
begin
  Result := (Status and TransmitStatusMask) in [TransmitStatusSuccess, TransmitStatusDirectDone];
end;

{ iwl_mvm_rx_tx_cmd_single (mvm/tx.c:1558): the queue reclaimed up to
  the SSN; a management frame not sent with success moves the management
  antenna on (tx.c:1626), a frame to the access point not sent with
  success before the port opens the station's (tx.c:1730). }
procedure TransmitStatus(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Response: TTransmitResponse;
  Failed: Boolean;
begin
  if not DecodeTransmitResponse(Payload, Length, Response) then
  begin
    Inc(Device^.Counters.DroppedMalformed);
    Exit;
  end;
  Failed := (Response.Status and TransmitStatusMask) <> TransmitStatusSuccess;
  if Device^.DataQueue.Active and (Response.Queue = Device^.DataQueue.Id) then
  begin
    if TransmitSucceeded(Response.Status) then
      Inc(Device^.Counters.TransmitAcknowledged)
    else
    begin
      Inc(Device^.Counters.TransmitFailed);
      Device^.Counters.TransmitLastFailure := Response.Status and TransmitStatusMask;
    end;
    if Failed and not Device^.Authorized then
      Device^.StationAntenna := NextAntenna(Byte(Device^.TxChains), Device^.StationAntenna);
    ReclaimQueue(@Device^.DataQueue, Response.Ssn);
  end
  else if Device^.ManagementQueue.Active and (Response.Queue = Device^.ManagementQueue.Id) then
  begin
    if not TransmitSucceeded(Response.Status) then
      Inc(Device^.Counters.ManagementFailed);
    if Failed then
    begin
      Device^.ManagementAntenna := NextAntenna(Byte(Device^.TxChains), Device^.ManagementAntenna);
      if not Device^.Authorized then
        Device^.StationAntenna := NextAntenna(Byte(Device^.TxChains), Device^.StationAntenna);
    end;
    ReclaimQueue(@Device^.ManagementQueue, Response.Ssn);
  end
  else
  begin
    NoteFixedRateStatus(Device, Response.Queue, Response.Status, Response.InitialRate);
    ReclaimAccessPointQueue(Device, Response.Queue, Response.Ssn);
  end;
  if Device^.Wireless <> nil then
    WirelessTransmitReady(Device^.Wireless);
end;

{ iwl_mvm_handle_missed_beacons_notif (IntelWireless.FirmwareEvents). }
procedure MissedBeacons(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Missed: TMissedBeacons;
begin
  if not DecodeMissedBeacons(Payload, Length, Missed) or (Device^.Wireless = nil) then
    Exit;
  case MissedBeaconsAction(Missed) of
    MissedBeaconConnectionLoss:
      if not Device^.LostReported then
      begin
        Device^.LostReported := True;
        Say(Device, 'missed ');
        DebugWriteDecimal(Missed.Consecutive);
        DebugWrite(' beacons in a row, ');
        DebugWriteDecimal(Missed.SinceLastReceived);
        DebugWriteLine(' since the last frame: the connection is lost');
        DebugEndMessage;
        WirelessConnectionLost(Device^.Wireless);
      end;
    MissedBeaconLoss:
      if Missed.SinceLastReceived = MissedBeaconsThreshold + 1 then
      begin
        Say(Device, 'beacon loss: ');
        DebugWriteDecimal(Missed.SinceLastReceived);
        DebugWriteLine(' beacons missed since the last frame');
        DebugEndMessage;
      end;
  end;
end;

{ A transmit queue of the station or of the access point reclaimed up to
  Index. }
procedure ReclaimQueueById(Device: PIntelDevice; QueueId, Index: Word);
begin
  if Device^.DataQueue.Active and (QueueId = Device^.DataQueue.Id) then
    ReclaimQueue(@Device^.DataQueue, Index)
  else if Device^.ManagementQueue.Active and (QueueId = Device^.ManagementQueue.Id) then
    ReclaimQueue(@Device^.ManagementQueue, Index)
  else
    ReclaimAccessPointQueue(Device, QueueId, Index);
end;

{ BA_NOTIF (compressed): the queues of an aggregate's frames reclaimed
  up to each TFD index (iwl_mvm_rx_ba_notif with the new TX API). }
procedure BlockAckNotification(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Ba: TCompressedBa;
  Index: Integer;
  QueueId, TfdIndex: Word;
  Tid: Byte;
begin
  if not DecodeCompressedBa(Payload, Length, Ba) then
    Exit;
  Inc(Device^.Counters.AggregateFrames, Ba.Transmitted);
  Inc(Device^.Counters.AggregateAcknowledged, Ba.Acknowledged);
  if Ba.TfdCount = 0 then
    Exit;
  for Index := 0 to Ba.TfdCount - 1 do
  begin
    CompressedBaTfd(Payload, Index, QueueId, TfdIndex, Tid);
    ReclaimQueueById(Device, QueueId, TfdIndex);
  end;
  if Ba.TxRate <> 0 then
    Device^.TransmitRate := RateHundredKbps(Ba.TxRate, Device^.RateVersion);
  if Device^.Wireless <> nil then
    WirelessTransmitReady(Device^.Wireless);
end;

{ SESSION_PROTECTION_NOTIF for the station's MAC. }
procedure SessionProtectionNotification(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Notification: TSessionProtectionNotification;
begin
  if not DecodeSessionProtection(Payload, Length, Notification) then
    Exit;
  if (Notification.Status <> 0) and (Notification.Start <> 0) then
    Exit;
  Device^.SessionProtected := False;
  if SessionProtectionLosesConnection(Device^.Associated, Device^.DtimPeriod) and not Device^.LostReported and
    (Device^.Wireless <> nil) then
  begin
    Device^.LostReported := True;
    Say(Device, 'the session protection ended with no beacon heard: the connection is lost');
    DebugWriteLine('');
    DebugEndMessage;
    WirelessConnectionLost(Device^.Wireless);
  end;
end;

procedure TlcUpdate(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Update: TTlcUpdate;
begin
  if not DecodeTlcUpdate(Payload, Length, Update) then
    Exit;
  if (Update.Flags and TlcNotifyRate) <> 0 then
    Device^.TransmitRate := RateHundredKbps(Update.Rate, Device^.RateVersion);
  if (Update.Flags and TlcNotifyAmsdu) <> 0 then
    Device^.AmsduSize := TlcAmsduSize(Update);
end;

{ CT_KILL_NOTIFICATION: the radio blocked as by its switch for
  ct_kill_duration (iwl_mvm_enter_ctkill; the radio switch's timer
  lifts it, IntelThermalCheck). }
procedure CtKill(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  Temperature: LongInt;
begin
  if DecodeCtKillTemperature(Payload, Length, Temperature) then
    Device^.Temperature := Temperature;
  Device^.ThermalUntil := UptimeMilliseconds + CtKillDurationMilliseconds;
  if Device^.ThermalBlocked then
    Exit;
  Device^.ThermalBlocked := True;
  Say(Device, 'critical temperature (CT kill, ');
  DebugWriteSignedDecimal(Temperature);
  DebugWriteLine(' C): the radio is blocked');
  DebugEndMessage;
  if (Device^.Wireless <> nil) and not Device^.HardwareBlocked then
    WirelessRadioChanged(Device^.Wireless, True);
end;

{ The capture (IntelWireless.Capture): the packet's first bytes kept
  when it is one of the data path's. }
procedure CaptureFirmwarePacket(Device: PIntelDevice; Group, Command: Byte; Sequence: Word; Payload: PByte;
  Length: Integer);
var
  Keep: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Keep := CaptureKeepBytes(Group, Command, Length, ReceiveDescriptorBytes);
  if Keep <= 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.CaptureLock);
  CapturePacket(Device^.Capture^, UptimeMilliseconds, Group, Command, Sequence, Payload, Length, Keep);
  ReleaseSpinLock(Device^.CaptureLock, PreviousLevel);
end;

function IntelCapture(Context: Pointer; Action: LongWord; Buffer: PByte; Capacity: Integer): Integer;
var
  Device: PIntelDevice;
  Capture: PCaptureBuffer;
  PreviousLevel: TPriorityLevel;
begin
  Device := PIntelDevice(Context);
  Result := 0;
  case Action of
    WirelessCaptureStart:
      begin
        if Device^.Capture = nil then
        begin
          Capture := PCaptureBuffer(AllocateZeroedKernelMemory(SizeOf(TCaptureBuffer)));
          if Capture = nil then
            Exit(-1);
          PreviousLevel := AcquireSpinLock(Device^.CaptureLock);
          Device^.Capture := Capture;
          ReleaseSpinLock(Device^.CaptureLock, PreviousLevel);
        end;
        PreviousLevel := AcquireSpinLock(Device^.CaptureLock);
        StartCapture(Device^.Capture^);
        ReleaseSpinLock(Device^.CaptureLock, PreviousLevel);
      end;
    WirelessCaptureStop:
      if Device^.Capture <> nil then
      begin
        PreviousLevel := AcquireSpinLock(Device^.CaptureLock);
        StopCapture(Device^.Capture^);
        ReleaseSpinLock(Device^.CaptureLock, PreviousLevel);
      end;
    WirelessCaptureRead:
      begin
        if (Device^.Capture = nil) or (Buffer = nil) then
          Exit(-1);
        PreviousLevel := AcquireSpinLock(Device^.CaptureLock);
        Result := WriteCaptureFile(Device^.Capture^, Buffer, Capacity);
        ReleaseSpinLock(Device^.CaptureLock, PreviousLevel);
      end;
  else
    Result := -1;
  end;
end;

procedure HandleFirmwarePacket(Context: Pointer; Group, Command: Byte; Sequence: Word; Payload: PByte;
  Length: Integer);
var
  Device: PIntelDevice;
  Error: TCommandError;
  ErrorWord: Integer;
  SentCommand: Word;
begin
  Device := PIntelDevice(Context);
  if (Device^.Capture <> nil) and Device^.Capture^.Active then
    CaptureFirmwarePacket(Device, Group, Command, Sequence, Payload, Length);
  if Group <= GroupLong then
    case Command of
      CommandRxMpdu: ReceiveMpdu(Device, Payload, Length);
      CommandTransmit: TransmitStatus(Device, Payload, Length);
      CommandScanComplete: ScanComplete(Device, Payload, Length);
      CommandScanIterationComplete: ScanIterationComplete(Device, Payload, Length);
      CommandScanStart:
        if Device^.ScanRunning and ScanSendLogged(Device) then
        begin
          Say(Device, 'the firmware started scan ');
          if Length >= 4 then
            DebugWriteDecimal(GetLong(Payload, 0));
          DebugWriteLine('');
          DebugEndMessage;
        end;
      CommandMissedBeacons: MissedBeacons(Device, Payload, Length);
      CommandBaNotification: BlockAckNotification(Device, Payload, Length);
      CommandDtsMeasurement: DecodeMeasuredTemperature(Payload, Length, Device^.Temperature);
      CommandMccChubUpdate: NoteRegulatoryNotification(Device, Payload, Length);
      CommandFrameRelease: HandleFrameRelease(Device, Payload, Length);
      CommandBarFrameRelease: HandleBarFrameRelease(Device, Payload, Length);
      CommandError:
        begin
          Inc(Device^.Counters.CommandErrors);
          { iwl_error_resp; the raw words too, as a layout that does
            not fit (an error type that is no FW_ERR_*) was seen. }
          Say(Device, 'the firmware refused a command: error 0x');
          if DecodeCommandError(Payload, Length, Error) then
          begin
            DebugWriteHex(Error.ErrorType, 8);
            DebugWrite(', command 0x');
            DebugWriteHex(Error.Command, 2);
            DebugWrite(', its sequence 0x');
            DebugWriteHex(Error.Sequence, 4);
            { What the host sent in that slot last. }
            SentCommand := CommandOfSequence(@Device^.Transport, Error.Sequence);
            if SentCommand <> $FFFF then
            begin
              DebugWrite(' (sent there: group 0x');
              DebugWriteHex(SentCommand shr 8, 2);
              DebugWrite(' command 0x');
              DebugWriteHex(SentCommand and $FF, 2);
              DebugWrite(')');
            end;
          end;
          DebugWrite(' (notification sequence 0x');
          DebugWriteHex(Sequence, 4);
          DebugWrite(', ');
          DebugWriteDecimal(Length);
          DebugWrite(' bytes:');
          ErrorWord := 0;
          while (ErrorWord < 6) and ((ErrorWord + 1) * 4 <= Length) do
          begin
            DebugWrite(' ');
            DebugWriteHex(GetLong(Payload, ErrorWord * 4), 8);
            Inc(ErrorWord);
          end;
          DebugWrite(')');
          DebugWriteLine('');
          DebugEndMessage;
        end;
    end
  else if (Group = GroupMacConfiguration) and (Command = CommandMissedBeaconsMld) then
    MissedBeacons(Device, Payload, Length)
  else if (Group = GroupMacConfiguration) and (Command = CommandSessionProtectionNotification) then
    SessionProtectionNotification(Device, Payload, Length)
  else if (Group = GroupDataPath) and (Command = CommandTlcUpdateNotification) then
    TlcUpdate(Device, Payload, Length)
  else if (Group = GroupPhyOperations) and (Command = CommandCtKillNotification) then
    CtKill(Device, Payload, Length)
  else if (Group = GroupPhyOperations) and (Command = CommandTemperatureNotification) then
    DecodeMeasuredTemperature(Payload, Length, Device^.Temperature)
  else if (Group = GroupMacConfiguration) and (Command = CommandRemainOnChannelNotification) then
    NoteRemainOnChannel(Device, Payload, Length);
end;

procedure HandleHardwareCauses(Context: Pointer; Causes: LongWord);
var
  Device: PIntelDevice;
  Blocked: Boolean;
begin
  Device := PIntelDevice(Context);
  if (Causes and (InterruptSoftwareError or InterruptHardwareError)) <> 0 then
  begin
    if Device^.Running then
    begin
      Device^.Running := False;
      Device^.Failed := True;
      Say(Device, 'firmware error (');
      if (Causes and InterruptSoftwareError) <> 0 then
        DebugWrite('software error')
      else
        DebugWrite('hardware error');
      DebugWriteLine('): the adapter stops');
      DebugEndMessage;
      NoteFirmwareError(@Device^.Transport);
      DumpFirmwareError(@Device^.Transport, Device^.LmacErrorTable, Device^.UmacErrorTable);
      if Device^.Wireless <> nil then
        WirelessFirmwareFailed(Device^.Wireless);
      ReportIntelFirmwareError(Device, 'firmware error');
    end;
  end;
  { The CT_KILL interrupt is only counted by iwlwifi's PCIe layer; the
    CT_KILL_NOTIFICATION does the blocking. }
  if (Causes and InterruptCtKill) <> 0 then
  begin
    Say(Device, 'CT kill interrupt (the firmware handles it)');
    DebugWriteLine('');
    DebugEndMessage;
  end;
  if (Causes and InterruptRfKill) <> 0 then
  begin
    Blocked := (ReadRegister(@Device^.Transport, CsrGeneralControl) and GeneralControlRfKillSwitch) = 0;
    if Blocked <> Device^.HardwareBlocked then
    begin
      Device^.HardwareBlocked := Blocked;
      if Device^.Wireless <> nil then
        WirelessRadioChanged(Device^.Wireless, Blocked or Device^.ThermalBlocked);
    end;
  end;
end;

end.
