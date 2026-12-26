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
  The words of the device manager's numbers (shared/Abi.Devices.inc):
  states as libdevices' statuses, status codes, buses, match ranks,
  candidates' outcomes, link kinds and event kinds. The same words are
  printed by devices, shown by the Device Manager and kept in JSON.
}
unit Devices.ManagerTexts;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model;

{ DeviceState* as a status (Found and Starting: starting; Removed: gone). }
function StatusOfDeviceState(State: LongWord): TDeviceStatus;
{ "found", "waiting", "no driver"... }
function DeviceStateText(State: LongWord): string;
{ DeviceStatus* in words, "DEVICE-WAITING/SUPPLIER-NO-DRIVER"; '' for none. }
function DeviceStatusCodeText(Code: LongWord): string;
function DeviceBusText(Bus: LongWord): string;
function DeviceBusOf(Bus: LongWord): TDeviceBus;
function DeviceRankText(Rank: LongWord): string;
function DeviceOutcomeText(Outcome: LongWord): string;
function DeviceLinkKindText(Kind: LongWord): string;
{ "added", "removed", "bound", "waiting", "events-lost"... }
function DeviceEventKindText(Kind: LongWord): string;
{ A resource ledger kind's word ("dma-buffer"), as the kernel's log has
  it. }
function DeviceLedgerKindText(Kind: LongWord): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls;

{ PENDING ABI: the Device Manager's M3 to M6 additions until
  Abi.Devices.inc has them (the commit marked ABI-DEPENDENT removes
  this). }
{$include PendingManagerAbi.inc}

function StatusOfDeviceState(State: LongWord): TDeviceStatus;
begin
  case State of
    DeviceStateFound, DeviceStateStarting: Result := StatusStarting;
    DeviceStateWaiting: Result := StatusWaiting;
    DeviceStateStarted: Result := StatusStarted;
    DeviceStateFailed: Result := StatusFailed;
    DeviceStateDisabled: Result := StatusDisabled;
    DeviceStateNoDriver: Result := StatusNoDriver;
    DeviceStateRemoving: Result := StatusRemoving;
    DeviceStateRemoved: Result := StatusGone;
    { A driver's stop (devices unbind, rebind, restart). }
    DeviceStateStopping: Result := StatusRemoving;
    DeviceStateStopped: Result := StatusWaiting;
    DeviceStateUnbound: Result := StatusNoDriver;
  else
    Result := StatusNotKnown;
  end;
end;

function DeviceStateText(State: LongWord): string;
begin
  case State of
    DeviceStateFound: Result := 'found';
    DeviceStateWaiting: Result := 'waiting';
    DeviceStateStarting: Result := 'starting';
    DeviceStateStarted: Result := 'started';
    DeviceStateFailed: Result := 'failed';
    DeviceStateDisabled: Result := 'disabled';
    DeviceStateNoDriver: Result := 'no driver';
    DeviceStateRemoving: Result := 'removing';
    DeviceStateRemoved: Result := 'removed';
    DeviceStateStopping: Result := 'stopping';
    DeviceStateStopped: Result := 'stopped';
    DeviceStateUnbound: Result := 'unbound';
  else
    Result := Format('state %d', [State]);
  end;
end;

function DeviceStatusCodeText(Code: LongWord): string;
begin
  case Code of
    DeviceStatusNone: Result := '';
    DeviceStatusWaitingKernelService: Result := 'DEVICE-WAITING/KERNEL-SERVICE';
    DeviceStatusWaitingSupplier: Result := 'DEVICE-WAITING/SUPPLIER-NOT-STARTED';
    DeviceStatusWaitingSupplierNoDriver: Result := 'DEVICE-WAITING/SUPPLIER-NO-DRIVER';
    DeviceStatusWaitingSupplierFailed: Result := 'DEVICE-WAITING/SUPPLIER-FAILED';
    DeviceStatusWaitingSupplierDisabled: Result := 'DEVICE-WAITING/SUPPLIER-DISABLED';
    DeviceStatusWaitingSupplierRemoved: Result := 'DEVICE-WAITING/SUPPLIER-REMOVED';
    DeviceStatusWaitingBusDevice: Result := 'DEVICE-WAITING/BUS-DEVICE';
    DeviceStatusWaitingParts: Result := 'DEVICE-WAITING/COMPOSITE-PARTS';
    DeviceStatusStartFailedDriver: Result := 'DEVICE-START-FAILED/DRIVER-ERROR';
    DeviceStatusStartFailedResources: Result := 'DEVICE-START-FAILED/NO-RESOURCES';
    DeviceStatusDisabledDriver: Result := 'DEVICE-DISABLED/DRIVER-DISABLED';
    DeviceStatusNoDriverMatch: Result := 'DEVICE-NO-DRIVER/NO-MATCH';
    DeviceStatusNoDriverDeclined: Result := 'DEVICE-NO-DRIVER/ALL-DECLINED';
    DeviceStatusNoDriverKernel: Result := 'DEVICE-NO-DRIVER/KERNEL-HANDLED';
    DeviceStatusRemoved: Result := 'DEVICE-REMOVED/GONE';
    DeviceStatusStopTimedOut: Result := 'DEVICE-FAILED/STOP-TIMED-OUT';
    DeviceStatusStopFailed: Result := 'DEVICE-FAILED/STOP-FAILED';
    DeviceStatusStoppedForRestart: Result := 'DEVICE-STOPPED/RESTARTING';
    DeviceStatusUnboundByAdministrator: Result := 'DEVICE-UNBOUND/BY-ADMINISTRATOR';
    DeviceStatusDriverFault: Result := 'DEVICE-FAILED/DRIVER-FAULT';
    DeviceStatusRecoveryLimit: Result := 'DEVICE-DISABLED/RECOVERY-LIMIT';
    DeviceStatusDriverHung: Result := 'DEVICE-DISABLED/DRIVER-HUNG';
    DeviceStatusRecovering: Result := 'DEVICE-STOPPED/RECOVERING';
    DeviceStatusNoDriverModuleUnloaded: Result := 'DEVICE-NO-DRIVER/MODULE-UNLOADED';
    DeviceStatusStoppedForSwap: Result := 'DEVICE-STOPPED/SWAPPING';
    DeviceStatusEjected: Result := 'DEVICE-STOPPED/EJECTED';
    DeviceStatusDisabledSafeMode: Result := 'DEVICE-DISABLED/SAFE-MODE';
    DeviceStatusDisabledLastKnownGood: Result := 'DEVICE-DISABLED/LAST-KNOWN-GOOD';
  else
    Result := Format('DEVICE-STATUS/%.4x', [Code]);
  end;
end;

function DeviceBusText(Bus: LongWord): string;
begin
  case Bus of
    DeviceBusRoot: Result := 'root';
    DeviceBusPci: Result := 'pci';
    DeviceBusUsb: Result := 'usb';
    DeviceBusAcpi: Result := 'acpi';
    DeviceBusI2c: Result := 'i2c';
    DeviceBusDeviceTree: Result := 'devicetree';
    DeviceBusSubFunction: Result := 'subfunction';
    DeviceBusComposite: Result := 'composite';
  else
    Result := Format('bus %d', [Bus]);
  end;
end;

function DeviceBusOf(Bus: LongWord): TDeviceBus;
begin
  case Bus of
    DeviceBusPci: Result := BusPci;
    DeviceBusUsb: Result := BusUsb;
    DeviceBusAcpi: Result := BusPlatform;
    DeviceBusI2c: Result := BusI2c;
    DeviceBusDeviceTree: Result := BusDeviceTree;
  else
    Result := BusSystem;
  end;
end;

function DeviceRankText(Rank: LongWord): string;
begin
  case Rank of
    0: Result := '';
    DeviceRankGenericFallback: Result := 'fallback';
    DeviceRankClass: Result := 'class';
    DeviceRankCompatible: Result := 'compatible';
    DeviceRankVendorDevice: Result := 'vendor+device';
    DeviceRankSubsystem: Result := 'subsystem';
    DeviceRankUserChoice: Result := 'user choice';
  else
    Result := Format('rank %d', [Rank]);
  end;
end;

function DeviceOutcomeText(Outcome: LongWord): string;
begin
  case Outcome of
    DeviceCandidateWon: Result := 'won';
    DeviceCandidateLowerRank: Result := 'lower rank';
    DeviceCandidateDisabled: Result := 'disabled';
    DeviceCandidateDeclined: Result := 'declined';
    DeviceCandidateFailed: Result := 'failed';
    DeviceCandidateNotTried: Result := 'not tried';
  else
    Result := 'not decided';
  end;
end;

function DeviceLinkKindText(Kind: LongWord): string;
begin
  case Kind of
    DeviceLinkParent: Result := 'parent';
    DeviceLinkInterrupt: Result := 'interrupt';
    DeviceLinkGpio: Result := 'gpio';
    DeviceLinkClock: Result := 'clock';
    DeviceLinkReset: Result := 'reset';
    DeviceLinkRegulator: Result := 'regulator';
    DeviceLinkPhy: Result := 'phy';
    DeviceLinkPwm: Result := 'pwm';
    DeviceLinkPinControl: Result := 'pin control';
    DeviceLinkPower: Result := 'power';
    DeviceLinkOrdering: Result := 'ordering';
    DeviceLinkCompositePart: Result := 'composite part';
    DeviceLinkPartner: Result := 'partner';
    DeviceLinkDma: Result := 'dma';
    DeviceLinkIommu: Result := 'iommu';
    DeviceLinkMailbox: Result := 'mailbox';
  else
    Result := Format('link %d', [Kind]);
  end;
end;

function DeviceEventKindText(Kind: LongWord): string;
begin
  case Kind of
    DeviceEventNodeAdded: Result := 'added';
    DeviceEventNodeRemoved: Result := 'removed';
    DeviceEventStateChanged: Result := 'state';
    DeviceEventDriverBound: Result := 'bound';
    DeviceEventDriverUnbound: Result := 'unbound';
    DeviceEventStartFailed: Result := 'start-failed';
    DeviceEventWaitingBegan: Result := 'waiting';
    DeviceEventWaitingEnded: Result := 'waiting-ended';
    DeviceEventPowerChanged: Result := 'power';
    DeviceEventFailureDetected: Result := 'failure';
    DeviceEventRecoveryStep: Result := 'recovery';
    DeviceEventFirmwareRequested: Result := 'firmware-requested';
    DeviceEventFirmwareAnswered: Result := 'firmware-answered';
    DeviceEventHardwareError: Result := 'hardware-error';
    DeviceEventDriverLoaded: Result := 'driver-loaded';
    DeviceEventDriverUnloaded: Result := 'driver-unloaded';
    DeviceEventConfigurationChanged: Result := 'configuration';
    DeviceEventActionRequested: Result := 'action';
    DeviceEventEventsLost: Result := 'events-lost';
    DeviceEventLedgerLeak: Result := 'ledger-leak';
    DeviceEventLedgerCheckFailed: Result := 'check-failed';
    DeviceEventPartArrived: Result := 'part-arrived';
    DeviceEventPartLost: Result := 'part-lost';
    DeviceEventPropertyChanged: Result := 'property';
    DeviceEventDriverStopped: Result := 'stopped';
  else
    Result := Format('kind-%d', [Kind]);
  end;
end;

function DeviceLedgerKindText(Kind: LongWord): string;
begin
  case Kind of
    DeviceLedgerHeap: Result := 'memory';
    DeviceLedgerDmaBuffer: Result := 'dma-buffer';
    DeviceLedgerDmaMapping: Result := 'dma-mapping';
    DeviceLedgerDeviceMemory: Result := 'device-memory';
    DeviceLedgerIoPorts: Result := 'io-ports';
    DeviceLedgerFirmware: Result := 'firmware';
    DeviceLedgerInterrupt: Result := 'interrupt';
    DeviceLedgerTimer: Result := 'timer';
    DeviceLedgerThread: Result := 'thread';
    DeviceLedgerDeferredCall: Result := 'deferred-call';
    DeviceLedgerDeviceFile: Result := 'device-file';
    DeviceLedgerNetworkAdapter: Result := 'network-adapter';
    DeviceLedgerBlockDevice: Result := 'block-device';
    DeviceLedgerAudio: Result := 'audio';
    DeviceLedgerInput: Result := 'input';
    DeviceLedgerDisplay: Result := 'display';
    DeviceLedgerClass: Result := 'class';
    DeviceLedgerEvent: Result := 'event';
    DeviceLedgerHandler: Result := 'handler';
  else
    Result := Format('kind-%d', [Kind]);
  end;
end;

end.
