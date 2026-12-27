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
  The USB HID class driver: takes HID interfaces (class 03h), one at a
  time, and hands their reports to a keyboard (Drivers.UsbKeyboard)
  and a pointer (Drivers.UsbPointer).

  Each HID interface has a report descriptor (GET_DESCRIPTOR 22h on the
  interface), parsed by Drivers.HidReports for a keyboard report and a
  pointer report. How the interface is driven (ChooseHidMode):

  - a boot keyboard interface (03/01/01) in the boot protocol: 8-byte
    reports straight to the keyboard. Unless its descriptor puts a
    pointer beside the keyboard by report id: then as below;
  - otherwise in the report protocol (asked for with SET_PROTOCOL on
    a boot interface: the firmware may have left it in the boot one):
    each report goes by its id to the keyboard (turned into the boot
    form), to the pointer, or nowhere (consumer and system control
    reports of a receiver);
  - a boot mouse (03/01/02) whose descriptor is of no use: the boot
    protocol's 3-byte reports.

  Consumer and system control reports (volume, media, brightness,
  sleep, the airplane mode key) go to the interface's control keys
  (Drivers.UsbControlKeys), found in the descriptor by
  Drivers.HidControlReports: an interface with only those (a receiver's
  or a keyboard's second interface) is driven for them alone.

  A keyboard's lock lights go out as its output report (SET_REPORT,
  report type output): the boot protocol's one byte, or the report the
  descriptor gives the LED page's usages; a keyboard in the report
  protocol whose descriptor has none gets no lights.

  A wireless keyboard and mouse receiver usually has a boot keyboard
  interface and a mouse interface (a boot mouse, or reports with ids:
  the mouse, consumer control, system control); each is a HID interface
  of its own, each driven here, each with its interrupt IN endpoint.

  The driver stops (docs/architecture/stop-and-start.md): keys and
  buttons held are released, the interrupt pipe was closed
  (Drivers.UsbInterfaces), and the keyboard and pointer wait in their
  pools; the next start on the same interface node takes the same
  keyboard again (usbkeyboardN keeps its name and its readers). The
  keyboard is an input device of the node for the input class's hold.
}
unit Drivers.UsbHid;

{$mode objfpc}
{$pointermath on}

interface

{ Registers the class driver with the USB core (before the controllers
  start). }
procedure RegisterUsbHidDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.InputClassHolds,
  Abi.SystemCalls,
  Kernel.Clock,
  Io.EventLatency,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.HidReports,
  Drivers.HidControlReports,
  Drivers.UsbControlKeys,
  Drivers.UsbKeyboard,
  Drivers.UsbKeyboardLights,
  Io.InputEvents,
  Drivers.UsbPointer,
  Drivers.UsbPower,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Debug.Output;

const
  RequestGetDescriptor = 6;
  RequestSetReport = $09;
  RequestSetIdle = $0A;
  ReportTypeOutput = 2;
  MaximumLightsReport = 64;
  RequestSetProtocol = $0B;
  StandardFromInterface = $81;
  ClassRequestToInterface = $21;
  BootProtocol = 0;
  ReportProtocol = 1;
  { The longest report descriptor read (Linux's limit too): the longest
    control transfer the USB core makes. }
  MaximumReportDescriptor = 4096;
  ReportDescriptorAttempts = 3;

type
  PHidInterface = ^THidInterface;
  THidInterface = record
    Usb: PUsbDevice;
    InterfaceNumber: Byte;
    IsBootInterface: Boolean;
    Mode: THidInterfaceMode;
    Description: THidDescription;
    Keyboard: PUsbKeyboard;
    Pointer: PUsbPointer;
    Controls: THidControlLayout;
    ControlKeys: PUsbControlKeys;
    HasLights: Boolean;
    Lights: THidLightsLayout;
    { A light is on (usbhid's ledcount): no autosuspend meanwhile. }
    LightsOn: Boolean;
    { Its interface node (the ledger owner of its probe). }
    NodeId: LongWord;
  end;

{ --- Reports ------------------------------------------------------------------ }

procedure HandleRoutedReport(Hid: PHidInterface; Data: PByte; Length: LongWord);
var
  Targets: THidReportTargets;
  Boot: TBootKeyboardReport;
begin
  Targets := HidReportTargets(Hid^.Description, Data, Length);
  if (HidTargetKeyboard in Targets) and (Hid^.Keyboard <> nil) and
     ReadKeyboardAsBoot(Hid^.Description.KeyboardLayout, Data, Length, Boot) then
    HandleUsbKeyboardReport(Hid^.Keyboard, Boot);
  if (HidTargetPointer in Targets) and (Hid^.Pointer <> nil) then
    HandleUsbPointerReport(Hid^.Pointer, Data, Length);
  if Hid^.ControlKeys <> nil then
    HandleUsbControlReport(Hid^.ControlKeys, Data, Length);
end;

var
  { The kernel-mode interrupt to event latency of boot keyboards
    (Io.EventLatency), from the report to its keys queued. }
  KeyboardLatencyPath: LongInt = NoLatencyPath;

procedure HandleReport(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Hid: PHidInterface;
  Boot: TBootKeyboardReport;
  Stamp: QWord;
begin
  Hid := PHidInterface(Context);
  case Hid^.Mode of
    HidModeBootKeyboard:
      if (Length >= BootKeyboardReportSize) and (Hid^.Keyboard <> nil) then
      begin
        Stamp := ClockNanoseconds div 1000;
        CopyMemory(@Boot[0], Data, BootKeyboardReportSize);
        HandleUsbKeyboardReport(Hid^.Keyboard, Boot);
        RecordLatency(KeyboardLatencyPath, MicrosecondsSince(Stamp));
      end;
    HidModeBootMouse:
      if Hid^.Pointer <> nil then
        HandleUsbPointerReport(Hid^.Pointer, Data, Length);
    HidModeReports:
      HandleRoutedReport(Hid, Data, Length);
  end;
end;

{ --- Lights ------------------------------------------------------------------- }

{ The keyboard's lights routine (Drivers.UsbKeyboardLights' thread). }
function SendHidLights(Context: Pointer; Lights: Byte): Boolean;
var
  Hid: PHidInterface;
  Report: array[0..MaximumLightsReport - 1] of Byte;
  Length: LongWord;
begin
  Hid := PHidInterface(Context);
  Length := BuildLightsReport(Hid^.Lights, Lights, @Report[0], SizeOf(Report));
  Result := (Length > 0) and UsbControlTransfer(Hid^.Usb, ClassRequestToInterface, RequestSetReport,
    (ReportTypeOutput shl 8) or Hid^.Lights.ReportId, Hid^.InterfaceNumber, @Report[0], Length);
  if Result then
    Hid^.LightsOn := Lights <> 0;
end;

{ hid_suspend for an autosuspend: not while a light is on or a key is
  held (the device marked busy instead, usbhid_mark_busy). }
function SuspendHidAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Hid: PHidInterface;
begin
  Hid := PHidInterface(Node^.DriverContext);
  if (Hid = nil) or (Hid^.Usb = nil) then
    Exit(RuntimePowerDone);
  if Hid^.LightsOn or ((Hid^.Keyboard <> nil) and UsbKeyboardHasKeysDown(Hid^.Keyboard)) then
  begin
    if Hid^.Usb^.Node <> nil then
      MarkDevicePowerBusy(Hid^.Usb^.Node);
    Exit(RuntimePowerBusy);
  end;
  Result := RuntimePowerDone;
end;

{ Where the keyboard's lights are, if it has any. }
procedure ChooseLights(Hid: PHidInterface);
begin
  if Hid^.Keyboard = nil then
    Exit;
  if Hid^.Mode = HidModeBootKeyboard then
  begin
    BootLightsLayout(Hid^.Lights);
    Hid^.HasLights := True;
  end
  else if Hid^.Description.HasLights then
  begin
    Hid^.Lights := Hid^.Description.LightsLayout;
    Hid^.HasLights := True;
  end;
  if Hid^.HasLights then
    SetUsbKeyboardLightsRoutine(Hid^.Keyboard, @SendHidLights, Hid);
end;

{ --- Setting the interface up -------------------------------------------------- }

{ The protocol the mode needs (boot interfaces only have the choice),
  and reports only when something changes for a keyboard. }
procedure ChooseProtocol(Hid: PHidInterface);
var
  Protocol: Word;
begin
  if Hid^.IsBootInterface then
  begin
    Protocol := ReportProtocol;
    if Hid^.Mode in [HidModeBootKeyboard, HidModeBootMouse] then
      Protocol := BootProtocol;
    UsbControlTransfer(Hid^.Usb, ClassRequestToInterface, RequestSetProtocol, Protocol, Hid^.InterfaceNumber, nil, 0);
  end;
  if (Hid^.Keyboard <> nil) or (Hid^.ControlKeys <> nil) then
    UsbControlTransfer(Hid^.Usb, ClassRequestToInterface, RequestSetIdle, 0, Hid^.InterfaceNumber, nil, 0);
end;

{ After waking from suspend to RAM: the device forgot its protocol; keys
  and buttons count as released. }
procedure ResumeHidInterface(Usb: PUsbDevice; Context: Pointer);
var
  Hid: PHidInterface;
begin
  Hid := PHidInterface(Context);
  if Hid^.Keyboard <> nil then
    ResetUsbKeyboard(Hid^.Keyboard);
  if Hid^.Pointer <> nil then
    ResetUsbPointer(Hid^.Pointer);
  ReleaseUsbControlKeys(Hid^.ControlKeys);
  ChooseProtocol(Hid);
end;

{ A held key must not go on repeating, a held button not stay down;
  the keyboard and pointer are left for the next device. }
procedure StopConsumers(Hid: PHidInterface);
begin
  if Hid^.Keyboard <> nil then
    StopUsbKeyboard(Hid^.Keyboard);
  if Hid^.Pointer <> nil then
    StopUsbPointer(Hid^.Pointer);
  StopUsbControlKeys(Hid^.ControlKeys);
  Hid^.Keyboard := nil;
  Hid^.Pointer := nil;
  Hid^.ControlKeys := nil;
end;

{ Unplugged: its consumers stop, and the interface's record is freed. }
procedure RemoveHidInterface(Usb: PUsbDevice; Context: Pointer);
var
  Hid: PHidInterface;
begin
  Hid := PHidInterface(Context);
  StopConsumers(Hid);
  UnregisterInputClassDevices(Hid^.NodeId);
  { Nothing calls it with Hid any more: its reports stopped with the
    slot, its lights routine was taken back (waiting for one being
    sent), and a gone device is not woken. }
  FreeKernelMemory(Hid);
end;

{ The driver stops: as an unplug, the record kept for the removal. }
function StopHidInterface(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Hid: PHidInterface;
begin
  Hid := PHidInterface(Context);
  if Hid^.Keyboard <> nil then
    ReleaseUsbKeyboardKeys(Hid^.Keyboard);
  StopConsumers(Hid);
  Result := True;
end;

procedure FreeHidInterface(Usb: PUsbDevice; Context: Pointer);
begin
  FreeKernelMemory(Context);
end;

{ The interface's report descriptor, parsed. Asked for after SET_IDLE
  (some devices answer nothing else first, as Linux found), and up to
  ReportDescriptorAttempts times: a device that has just been
  configured may not answer the first request. }
function ReadReportDescriptor(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo;
  out Description: THidDescription; out Controls: THidControlLayout): Boolean;
var
  Length: Word;
  Descriptor: PByte;
  Attempt: Integer;
  Read: Boolean;
begin
  ZeroMemory(@Description, SizeOf(Description));
  ZeroMemory(@Controls, SizeOf(Controls));
  Length := UsbInterface^.HidReportLength;
  if (Length = 0) or (Length > MaximumReportDescriptor) then
    Exit(False);
  Descriptor := PByte(AllocateKernelMemory(Length));
  if Descriptor = nil then
    Exit(False);
  UsbControlTransfer(Usb, ClassRequestToInterface, RequestSetIdle, 0, UsbInterface^.Number, nil, 0);
  Read := False;
  Attempt := 0;
  while not Read and (Attempt < ReportDescriptorAttempts) and not Usb^.IsGone do
  begin
    Read := UsbControlTransfer(Usb, StandardFromInterface, RequestGetDescriptor,
      Word(UsbDescriptorHidReport) shl 8, UsbInterface^.Number, Descriptor, Length);
    Inc(Attempt);
  end;
  Result := Read and ParseHidDescription(Descriptor, Length, Description);
  if Read then
    ParseHidControls(Descriptor, Length, Controls);
  FreeKernelMemory(Descriptor);
end;

{ The keyboard and pointer the mode calls for; False if none could be
  had. }
function CreateConsumers(Hid: PHidInterface): Boolean;
var
  Layout: THidPointerLayout;
begin
  case Hid^.Mode of
    HidModeBootKeyboard:
      Hid^.Keyboard := CreateUsbKeyboard;
    HidModeBootMouse:
      begin
        BootMouseLayout(Layout);
        Hid^.Pointer := CreateUsbPointer(Layout);
      end;
    HidModeReports:
      begin
        if Hid^.Description.HasKeyboard then
          Hid^.Keyboard := CreateUsbKeyboard;
        if Hid^.Description.HasPointer then
          Hid^.Pointer := CreateUsbPointer(Hid^.Description.PointerLayout);
        if Hid^.Controls.FieldCount > 0 then
          Hid^.ControlKeys := CreateUsbControlKeys(Hid^.Controls);
      end;
  end;
  Result := (Hid^.Keyboard <> nil) or (Hid^.Pointer <> nil) or (Hid^.ControlKeys <> nil);
end;

{ --- Log ------------------------------------------------------------------------ }

procedure WriteInterfaceStart(Usb: PUsbDevice; Number: Byte);
begin
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': interface ');
  DebugWriteDecimal(Number);
  DebugWrite(': ');
end;

procedure WriteReportUse(Name: PChar; Present: Boolean; Id: Byte; UsesIds: Boolean);
begin
  DebugWrite(Name);
  if not Present then
    DebugWrite(' none')
  else if UsesIds then
  begin
    DebugWrite(' report ');
    DebugWriteDecimal(Id);
  end
  else
    DebugWrite(' yes');
end;

{ The reports holding control keys (media, system, radio). }
procedure WriteControlUse(Hid: PHidInterface);
var
  Index: Integer;
  Previous: Integer;
begin
  DebugWrite(', control keys');
  if Hid^.ControlKeys = nil then
  begin
    DebugWrite(' none');
    Exit;
  end;
  if not Hid^.Controls.UsesReportIds then
  begin
    DebugWrite(' yes');
    Exit;
  end;
  DebugWrite(' report');
  Previous := -1;
  for Index := 0 to Hid^.Controls.FieldCount - 1 do
    if Hid^.Controls.Fields[Index].ReportId <> Previous then
    begin
      Previous := Hid^.Controls.Fields[Index].ReportId;
      DebugWrite(' ');
      DebugWriteDecimal(Previous);
    end;
end;

{ How the interface is driven: the protocol, and with report ids which
  report goes where (the others are ignored). }
procedure WriteHidSummary(Hid: PHidInterface);
var
  Index: Integer;
begin
  DebugBeginMessage;
  WriteInterfaceStart(Hid^.Usb, Hid^.InterfaceNumber);
  case Hid^.Mode of
    HidModeBootKeyboard: DebugWriteLine('HID boot protocol keyboard');
    HidModeBootMouse: DebugWriteLine('HID boot protocol mouse (its report descriptor was of no use)');
  else
    begin
      DebugWrite('HID report protocol');
      if Hid^.Description.UsesReportIds then
      begin
        DebugWrite(', report ids');
        for Index := 0 to Hid^.Description.ReportCount - 1 do
        begin
          DebugWrite(' ');
          DebugWriteDecimal(Hid^.Description.ReportIds[Index]);
        end;
      end;
      DebugWrite(': ');
      WriteReportUse('keyboard', Hid^.Keyboard <> nil, Hid^.Description.KeyboardLayout.ReportId,
        Hid^.Description.UsesReportIds);
      DebugWrite(', ');
      WriteReportUse('pointer', Hid^.Pointer <> nil, Hid^.Description.PointerLayout.ReportId,
        Hid^.Description.UsesReportIds);
      WriteControlUse(Hid);
      DebugWriteLine('');
    end;
  end;
  DebugEndMessage;
end;

procedure WriteNotTaken(Usb: PUsbDevice; Number: Byte; Reason: PChar);
begin
  DebugBeginMessage;
  WriteInterfaceStart(Usb, Number);
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

{ --- Taking an interface ---------------------------------------------------------- }

{ The keyboard is an input device of the interface's node (the input
  class lets its keys go when the driver stops, and lists it). }
procedure RegisterInputs(Hid: PHidInterface);
var
  PreviousOwner: TLedgerOwner;
begin
  if (Hid^.Keyboard = nil) or (Hid^.NodeId = LedgerOwnerKernel) then
    Exit;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  RegisterInputClassDevice(Hid^.NodeId, @Hid^.Keyboard^.Lights.Name[0], nil, @ReleaseUsbKeyboardKeys,
    Hid^.Keyboard);
  LeaveLedgerOwner(PreviousOwner);
end;

function ProbeUsbHid(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Hid: PHidInterface;
  Endpoint: TUsbEndpointInfo;
  Description: THidDescription;
  Controls: THidControlLayout;
  Parsed: Boolean;
  Mode: THidInterfaceMode;
begin
  Result := False;
  if (UsbInterface^.InterfaceClass <> UsbClassHid) or
     not FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, Endpoint) then
    Exit;
  Parsed := ReadReportDescriptor(Usb, UsbInterface, Description, Controls);
  Mode := ChooseHidMode(UsbInterface^.Subclass, UsbInterface^.Protocol, Parsed, Description);
  { Only control keys (a media key interface): its reports. }
  if (Mode = HidModeNone) and (Controls.FieldCount > 0) then
    Mode := HidModeReports;
  if Mode = HidModeNone then
  begin
    if Parsed then
      WriteNotTaken(Usb, UsbInterface^.Number, 'HID reports with no keyboard or pointer')
    else
      WriteNotTaken(Usb, UsbInterface^.Number, 'HID report descriptor not read or not understood');
    Exit;
  end;
  Hid := PHidInterface(AllocateZeroedKernelMemory(SizeOf(THidInterface)));
  if Hid = nil then
    Exit;
  Hid^.Usb := Usb;
  Hid^.InterfaceNumber := UsbInterface^.Number;
  Hid^.IsBootInterface := UsbInterface^.Subclass = UsbSubclassHidBoot;
  Hid^.Mode := Mode;
  Hid^.Description := Description;
  Hid^.Controls := Controls;
  Hid^.NodeId := CurrentLedgerOwner;
  if not CreateConsumers(Hid) then
  begin
    WriteNotTaken(Usb, UsbInterface^.Number, 'HID left alone: too many keyboards or pointers');
    FreeKernelMemory(Hid);
    Exit;
  end;
  Result := True;
  ChooseProtocol(Hid);
  ChooseLights(Hid);
  UsbAddResumeHandler(Usb, @ResumeHidInterface, Hid);
  UsbAddRemovalHandler(Usb, @RemoveHidInterface, Hid);
  UsbSetInterfaceContext(Usb, Hid);
  { usbhid_open's: the input is always open here. }
  UsbInterfaceNeedsRemoteWakeup(Usb, True);
  RegisterInputs(Hid);
  WriteHidSummary(Hid);
  if not UsbStartInterruptIn(Usb, Endpoint.Address, Endpoint.MaximumPacket, Endpoint.Interval, @HandleReport, Hid) then
    WriteNotTaken(Usb, UsbInterface^.Number, 'its interrupt IN endpoint could not be started');
end;

var
  HidMatches: array[0..1] of TDeviceMatch;
  HidDriver: TDriverDescription;

{ usbhid's hid_usb_ids: every HID interface. }
procedure RegisterUsbHidDriver;
begin
  KeyboardLatencyPath := FindLatencyPath('usb-keyboard', EventLatencyKernelMode);
  { Linux's hid-generic: every HID interface, but the last choice
    (DeviceRankGenericFallback): a driver with a rule for the device
    (the game pads', a Framework module's backlight) is tried first
    whichever registered first, and one registered later takes the
    interface from it (Modules.Requests, as hid_bus's reprobe does). }
  HidMatches[0] := UsbInterfaceClassMatch(UsbClassHid, MatchAny, MatchAny, nil);
  HidMatches[0].Rank := DeviceRankGenericFallback;
  HidMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(HidDriver, 'hid', @HidMatches[0], @ProbeUsbHid);
  SetUsbInterfaceDriverStop(HidDriver, @StopHidInterface, @FreeHidInterface);
  { hid_driver's supports_autosuspend and suspend (its resume restarts
    the input pipe, which the USB core does here). }
  HidDriver.Flags := HidDriver.Flags or DriverFlagUsbSupportsAutosuspend;
  HidDriver.RuntimeSuspend := @SuspendHidAtRuntime;
  { The input test's counts (Io.Startup.WriteKeyboardSummary). }
  SetKeyboardCounter(KeyboardCounterUsbKeys, @UsbKeyboardKeyCount);
  SetKeyboardCounter(KeyboardCounterUsbRepeats, @UsbKeyboardRepeatCount);
  SetKeyboardCounter(KeyboardCounterLightsReports, @LightsReportsSent);
end;

end.
