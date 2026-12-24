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
  The adapter record of Intel's Wi-Fi driver (Drivers.IntelWireless) and
  what runs on it between the probe and the stop: the log lines, the
  options, the radio switch poll, the firmware's arrival and the
  bring-up thread, suspend and resume.
}
unit IntelWireless.AdapterBringUp;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.Events,
  Io.Pci,
  IntelWireless.Operation;

const
  RfKillPollMilliseconds = 1000;

type
  PIntelAdapter = ^TIntelAdapter;
  TIntelAdapter = record
    Device: TIntelDevice;
    RfKillTimer: TTimer;
    RfKillCall: TDeferredCall;
    { A driver's stop: no more firmware asked for or bring-up started;
      BringUpEnded is signalled when the firmware's answers and the
      bring-up after them are done. }
    Stopping: Boolean;
    BringUpEnded: TEvent;
  end;

procedure Say(Pci: PPciDevice; Text: PChar);
procedure SayEnd;
function OptionOff(Name: PChar): Boolean;
function OptionOn(Name: PChar): Boolean;
{ iwl.wowlan: on (a magic packet or the connection lost), magic,
  disconnect; off (the default) stops the firmware at suspend. }
function WakeOptionFilter: LongWord;
{ The radio switch's poll (the deferred call of RfKillTimer). }
procedure CheckRadioSwitch(Context: Pointer);
{ Asks for the next firmware file, from Device.Api down. }
procedure RequestNextFirmware(Adapter: PIntelAdapter);
procedure SuspendAdapter(Context: Pointer);
procedure ResumeAdapter(Context: Pointer);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Abi.SystemCalls,
  Kernel.Options,
  Io.Firmware,
  Io.PowerManagement,
  Processes.Thread,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  IntelWireless.Bytes,
  IntelWireless.Registers,
  IntelWireless.Models,
  IntelWireless.FirmwareFile,
  IntelWireless.Nvm,
  IntelWireless.Transport,
  IntelWireless.Receive,
  IntelWireless.Commands,
  IntelWireless.WakeOnWireless,
  IntelWireless.AccessPoint,
  Kernel.Clock,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Debug.Output;

procedure Say(Pci: PPciDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
  DebugWrite(' 8086:');
  DebugWriteHex(Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

function OptionOff(Name: PChar): Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and ((Value[0] = 'o') and (Value[1] = 'f') or
    (Value[0] = '0'));
end;

function OptionOn(Name: PChar): Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and ((Value[0] = 'o') and (Value[1] = 'n') or
    (Value[0] = '1'));
end;

{ iwl.wowlan: on (a magic packet or the connection lost), magic,
  disconnect; off (the default) stops the firmware at suspend. }
function WakeOptionFilter: LongWord;
var
  Value: array[0..15] of Char;
begin
  Result := 0;
  if not GetKernelOptionValue('iwl.wowlan', @Value[0], SizeOf(Value)) then
    Exit;
  case Value[0] of
    'o', '1':
      if Value[1] <> 'f' then
        Result := WowlanWakeOnMagicPacket or WowlanWakeOnBeaconMiss or WowlanWakeOnLinkChange;
    'm': Result := WowlanWakeOnMagicPacket;
    'd': Result := WowlanWakeOnBeaconMiss or WowlanWakeOnLinkChange;
  end;
end;

procedure CheckRadioSwitch(Context: Pointer);
var
  Adapter: PIntelAdapter;
  Blocked: Boolean;
begin
  Adapter := PIntelAdapter(Context);
  if Adapter^.Stopping then
    Exit;
  Blocked := (ReadRegister(@Adapter^.Device.Transport, CsrGeneralControl) and GeneralControlRfKillSwitch) = 0;
  if Blocked <> Adapter^.Device.HardwareBlocked then
  begin
    Adapter^.Device.HardwareBlocked := Blocked;
    Say(Adapter^.Device.Transport.Pci, 'radio switch ');
    if Blocked then
      DebugWrite('off (hardware rfkill)')
    else
      DebugWrite('on');
    SayEnd;
    if Adapter^.Device.Wireless <> nil then
      WirelessRadioChanged(Adapter^.Device.Wireless, Blocked or Adapter^.Device.ThermalBlocked);
  end;
  { CT-kill done by the firmware: the block lifts after
    ct_kill_duration (check_exit_ctkill with the thermal handling in the
    firmware). }
  if Adapter^.Device.ThermalBlocked and (UptimeMilliseconds >= Adapter^.Device.ThermalUntil) then
  begin
    Adapter^.Device.ThermalBlocked := False;
    Say(Adapter^.Device.Transport.Pci, 'the critical temperature block ends');
    SayEnd;
    if (Adapter^.Device.Wireless <> nil) and not Blocked then
      WirelessRadioChanged(Adapter^.Device.Wireless, False);
  end;
  SetTimer(Adapter^.RfKillTimer, RfKillPollMilliseconds, Adapter^.RfKillCall);
end;

{ --- Bring-up ----------------------------------------------------------- }

{ The access point and P2P routines, on firmware with the MLD interface
  unless iwl.ap=off (IntelWireless.AccessPoint). }
procedure OfferAccessPoint(Adapter: PIntelAdapter);
var
  Device: PIntelDevice;
  Extensions: TWirelessDriverExtensions;
begin
  Device := @Adapter^.Device;
  Device^.Capabilities.Flags := Device^.Capabilities.Flags and not (CapabilityAccessPoint or CapabilityPeerToPeer);
  if OptionOff('iwl.ap') or (Device^.Wireless = nil) or not IntelDriverExtensions(Device, Extensions) then
    Exit;
  Device^.Capabilities.Flags := Device^.Capabilities.Flags or CapabilityAccessPoint;
  if Assigned(Extensions.RemainOnChannel) then
    Device^.Capabilities.Flags := Device^.Capabilities.Flags or CapabilityPeerToPeer;
  SetWirelessDriverExtensions(Device^.Wireless, Extensions);
end;

procedure BringUp(Context: Pointer);
var
  Adapter: PIntelAdapter;
  Device: PIntelDevice;
begin
  Adapter := PIntelAdapter(Context);
  Device := @Adapter^.Device;
  if BringUpFirmware(Device) then
  begin
    CopyMemory(@Device^.Capabilities.FirmwareVersion[0], @Device^.Image^.VersionText[0], 32);
    OfferAccessPoint(Adapter);
    if Device^.Wireless <> nil then
      UpdateWirelessCapabilities(Device^.Wireless, Device^.Capabilities);
    Say(Device^.Transport.Pci, 'ready: ');
    DebugWrite(Device^.Name);
    DebugWrite(', firmware ');
    DebugWrite(@Device^.Image^.VersionText[0]);
    SayEnd;
  end
  else
  begin
    Device^.Failed := True;
    if Device^.Wireless <> nil then
      WirelessFirmwareFailed(Device^.Wireless);
  end;
end;

{ The bring-up thread: it ends as the kernel's before it says so. }
procedure BringUpThread(Context: Pointer);
begin
  BringUp(Context);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PIntelAdapter(Context)^.BringUpEnded);
end;

procedure StartBringUp(Adapter: PIntelAdapter);
begin
  if Adapter^.Stopping then
  begin
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  ResetEvent(Adapter^.BringUpEnded);
  { 256 KiB: the bring-up runs the platform's AML (IntelWireless.PlatformAcpi). }
  if CreateSystemThread(@BringUpThread, Adapter, 12, 'iwlwifi', False, 256 * 1024) = nil then
  begin
    BringUp(Adapter);
    SignalEvent(Adapter^.BringUpEnded);
  end;
end;


procedure PnvmArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Context);
  Adapter^.Device.PnvmData := Data;
  Adapter^.Device.PnvmSize := Size;
  StartBringUp(Adapter);
end;

procedure FirmwareArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PIntelAdapter;
  Device: PIntelDevice;
begin
  Adapter := PIntelAdapter(Context);
  Device := @Adapter^.Device;
  if Adapter^.Stopping then
  begin
    { iwl_req_fw_callback's end: what arrived is released at removal. }
    if Data <> nil then
      ReleaseFirmware(Data);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  if Data = nil then
  begin
    Dec(Device^.Api);
    if Device^.Api >= LowestFirmwareApi then
    begin
      RequestNextFirmware(Adapter);
      Exit;
    end;
    Say(Device^.Transport.Pci, 'no firmware found (intel/iwlwifi/');
    DebugWrite(Device^.Stem);
    DebugWrite('-59..89.ucode in /lib/firmware; make wifi-firmware, then make system-disk)');
    SayEnd;
    Device^.Failed := True;
    if Device^.Wireless <> nil then
      WirelessFirmwareFailed(Device^.Wireless);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  ParseFirmwareFile(Data, Size, Device^.Image^);
  if not Device^.Image^.Valid then
  begin
    Say(Device^.Transport.Pci, 'the firmware file is unusable: ');
    DebugWrite(Device^.Image^.Problem);
    SayEnd;
    FreeKernelMemory(Data);
    Device^.Failed := True;
    if Device^.Wireless <> nil then
      WirelessFirmwareFailed(Device^.Wireless);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  Device^.FirmwareData := Data;
  Device^.FirmwareSize := Size;
  Say(Device^.Transport.Pci, 'firmware ');
  DebugWrite(@Device^.Image^.VersionText[0]);
  DebugWrite(' (API ');
  DebugWriteDecimal(Device^.Api);
  DebugWrite('): ');
  DebugWriteDecimal(Device^.Image^.LmacCount);
  DebugWrite(' LMAC, ');
  DebugWriteDecimal(Device^.Image^.UmacCount);
  DebugWrite(' UMAC, ');
  DebugWriteDecimal(Device^.Image^.PagingCount);
  DebugWrite(' paging sections, IML ');
  DebugWriteDecimal(Device^.Image^.ImlLength);
  DebugWrite(' bytes');
  if HasCapability(Device^.Image^, CapabilityMldApi) then
    DebugWrite(', MLD API');
  SayEnd;
  PnvmName(Device^.Stem, @Device^.PnvmFileName[0]);
  RequestFirmware(@Device^.PnvmFileName[0], @PnvmArrived, Adapter);
end;

procedure RequestNextFirmware(Adapter: PIntelAdapter);
begin
  FirmwareName(Adapter^.Device.Stem, Adapter^.Device.Api, @Adapter^.Device.FirmwareName[0]);
  RequestFirmware(@Adapter^.Device.FirmwareName[0], @FirmwareArrived, Adapter);
end;

{ --- Suspend to RAM ------------------------------------------------------- }

procedure SuspendAdapter(Context: Pointer);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Context);
  CancelTimer(Adapter^.RfKillTimer);
  if not Adapter^.Device.Running then
    Exit;
  { Wake-on-WLAN: the firmware stays up watching the connection; the
    layer hears of the connection's end after waking. }
  if ArmWakeOnWireless(@Adapter^.Device) then
  begin
    Adapter^.Device.Running := False;
    Exit;
  end;
  if Adapter^.Device.Wireless <> nil then
    WirelessConnectionLost(Adapter^.Device.Wireless);
  ShutDownFirmware(@Adapter^.Device);
  Adapter^.Device.Failed := False;
end;

procedure ResumeAdapter(Context: Pointer);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Context);
  SetTimer(Adapter^.RfKillTimer, RfKillPollMilliseconds, Adapter^.RfKillCall);
  if Adapter^.Device.WakeArmed then
  begin
    ReadWakeReason(@Adapter^.Device);
    { The connection is joined again on a fresh firmware. }
    Adapter^.Device.Running := True;
    ShutDownFirmware(@Adapter^.Device);
    if Adapter^.Device.Wireless <> nil then
      WirelessConnectionLost(Adapter^.Device.Wireless);
  end;
  if (Adapter^.Device.FirmwareData <> nil) and not Adapter^.Device.Failed then
    StartBringUp(Adapter);
end;

end.
