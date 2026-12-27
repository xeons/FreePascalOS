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
  Talking to the system settings service (userland/systemsettings), which
  makes the changes to the machine that only root may make, for the
  users who may ask for them: the time zone, the date and time, time
  synchronization, whether the battery backed clock keeps local time, the
  sound outputs' remembered volumes and the default output, the user
  accounts, the network's settings (each interface's address or DHCP,
  the DNS servers), the power profile and the processors' limits,
  processors taken offline, scheduling groups, real-time policies of
  other users' threads and the kernel options of the next boots.

  It runs as root and serves the port "systemsettings". The kernel tells
  it who connected (CallGetChannelPeer), and it decides by that and by
  the password a request carries (Authorization):
    - root may ask for anything, without a password;
    - anyone may set the sound (the volumes, the mute, the default
      output), as anyone at the machine could turn its knobs, the
      theme (the look of every window), the power profile, the
      backlight's brightness, the battery's charge limit and what
      closing the lid does;
    - a user may change their own password and full name with their own
      password;
    - everything else needs an administrator: root's password, or the
      caller's own password when the caller is a member of the group
      "wheel" (as sudo asks).
  A wrong password is answered ErrorAccessDenied after a pause, so
  passwords cannot be tried quickly. Each request is one
  TSystemSettingsRequest answered by one TSystemSettingsReply; nothing
  else is said on the channel.

  Why a service rather than set-user-ID helpers: one program, small and
  reviewed, holds every privileged change, checks every caller the same
  way, and keeps what it changes in the system's settings
  (libconfiguration, /etc/settings) for the next boot, when it gives the
  kernel the remembered zone, volumes and default output again. The
  graphical Control Panel and the command-line tools (timezone, date -s,
  mixer -r) all ask it, so they share one implementation.
}
unit Sys.SystemSettings;

{$mode objfpc}{$H+}

interface

const
  SystemSettingsPortName = 'systemsettings';

  { TSystemSettingsRequest.Code. }
  { Is Authorization an administrator's? Changes nothing. }
  SystemRequestCheckAdministrator = 1;
  { Text: the zone's name (Sys.TimeZones); remembered as Time/Zone. }
  SystemRequestSetTimeZone = 2;
  { Time: the new date and time (UTC). }
  SystemRequestSetClock = 3;
  { Output: the output's number; Volume: 0-100; Flags:
    SystemFlagMuted. Applied and remembered (Sound/N/Volume,
    Sound/N/Muted). Anyone may. }
  SystemRequestSetVolume = 4;
  { Output: the default output from now on (Sound/DefaultOutput).
    Anyone may. }
  SystemRequestSetDefaultOutput = 5;
  { UserName, FullName, Password: a new account (Util.AccountChanges:
    the next free id, a group of its own, a home with the right owner
    and modes, /bin/sh); Flags: SystemFlagAdministrator puts it in
    "wheel" too. }
  SystemRequestAddUser = 6;
  { UserName; Flags: SystemFlagRemoveHome removes the home too. }
  SystemRequestRemoveUser = 7;
  { UserName, Password: the new password. }
  SystemRequestSetPassword = 8;
  { UserName, FullName. }
  SystemRequestSetFullName = 9;
  { UserName; Text: the supplementary groups, comma separated (the
    primary group stays). }
  SystemRequestSetGroups = 10;
  { NetworkInterface: an interface (eth0); NetworkMethod: "static",
    "dhcp" or "none"; NetworkAddress: its address with the prefix
    ("10.0.2.15/24"; needed for static, otherwise kept for later if
    given); NetworkGateway: the default route's gateway, on that
    network, or empty; Flags: SystemFlagInterfaceUp; NetworkIpv6Method:
    "auto", "dhcpv6", "static" or "none" (empty: the IPv6 settings stay as they
    are), NetworkIpv6Address ("fd00::10/64", needed for static) and
    NetworkIpv6Gateway (or empty). Checked
    (Configuration.NetworkSettings) and written to
    /etc/settings/Network.settings, which the network service applies
    as soon as it changes. }
  SystemRequestSetNetworkInterface = 11;
  { Text: the DNS servers, separated by commas or spaces (empty: those
    DHCP gives); SearchDomain: where names without a dot are looked up
    (or empty). Written to Network.settings as above. }
  SystemRequestSetDnsServers = 12;
  { Text: the theme's key (Windowing.Theme: "contour", "classic"), a
    short name of lower-case letters, digits and hyphens; remembered as
    Appearance/Theme, which the display server and every program
    follow. Anyone may, as the look is the machine's. }
  SystemRequestSetTheme = 13;
  { Text: the accent (Windowing.Accents: a preset's name, "blue", or a
    colour, "#1f6feb"); remembered as Appearance/Accent, which the
    themes that follow an accent use. Anyone may, as with the theme. }
  SystemRequestSetAccent = 14;
  { Profile: the power profile (PowerProfile*), applied and remembered
    as Power/Profile. Anyone may, as anyone at the machine could pick
    how it trades speed for battery. }
  SystemRequestSetPowerProfile = 15;
  { MinimumLevel, MaximumLevel: the range of performance levels the
    processors' clock requests are held within (0 ..
    PerformanceLevelScale; 0 and the scale: no limit), applied and
    remembered (Power/MinimumLevel, Power/MaximumLevel). }
  SystemRequestSetPerformanceLimits = 16;
  { ProcessorIndex; Flags: SystemFlagOnline to bring it back, else it is
    taken out of scheduling (never the boot processor or the last one).
    For this boot only. }
  SystemRequestSetProcessorOnline = 17;
  { Text: the new scheduling group's name; GroupId: the group it goes
    in (0: the top). The new group's id: Sys.SchedulingGroups'
    FindSchedulingGroup. }
  SystemRequestCreateSchedulingGroup = 18;
  { GroupId: an empty group to remove. }
  SystemRequestDeleteSchedulingGroup = 19;
  { GroupId, Weight (1-10000), QuotaNanoseconds of every
    PeriodNanoseconds (0: no cap). }
  SystemRequestSetSchedulingGroupLimits = 20;
  { ProcessId into GroupId (0: out of every named group). }
  SystemRequestMoveToSchedulingGroup = 21;
  { ProcessId, ThreadId (AllThreadsOfProcess: every thread), Policy
    (SchedulingPolicy*), Priority (16-30 for first in first out and
    round robin), RuntimeNanoseconds, DeadlineNanoseconds and
    PeriodNanoseconds for the deadline policy. ErrorBusy: the deadline
    threads would not fit (admission). }
  SystemRequestSetThreadScheduling = 22;
  { Text: one kernel option for the next boots, "NAME=VALUE" (or
    "NAME=" to remove it): isolcpus (a processor list, never processor
    0) or realtimelimit (a percentage, 0 or 100: none). Written into the
    boot volume's options file (Util.BootOptions); ErrorNotFound when
    there is no boot volume to write to (a network boot). }
  SystemRequestSetBootOption = 23;
  { PlatformValue: the backlight's level (0 to BacklightLevelScale),
    applied and remembered (Display/Brightness). Anyone may, as with the
    volume. }
  SystemRequestSetBrightness = 24;
  { PlatformValue: the battery's charge limit in percent (50-100; 100:
    none), applied and remembered (Power/ChargeLimit). Anyone may, as
    with the power profile. }
  SystemRequestSetChargeLimit = 25;
  { PlatformValue: what closing the lid does (LidAction*), applied and
    remembered (Power/LidAction). Anyone may. }
  SystemRequestSetLidAction = 26;
  { PlatformValue: every fan's duty in percent, or PlatformFanAutomatic
    to give the fans back to the embedded controller. For this boot
    only (the fans start automatic). }
  SystemRequestSetFanDuty = 27;
  { PlatformValue: the keyboard backlight in percent (0-100), applied and
    remembered (Keyboard/Backlight). Anyone may, as with the brightness. }
  SystemRequestSetKeyboardBacklight = 28;
  { PlatformValue: 1 to let the ambient light set the backlight, 0 not
    to; applied and remembered (Display/AutoBrightness). Anyone may. }
  SystemRequestSetAutoBrightness = 29;
  { PlatformValue: when USB4 and Thunderbolt tunnels are set up
    (Usb4TunnelPolicy*), applied and remembered (Devices/Usb4Tunnels).
    Administrators only: a PCIe tunnel gives a device memory access. }
  SystemRequestSetUsb4Policy = 30;
  { Text: a connected USB4 device's UID in hex ("" for every device
    connected now) whose PCIe tunnel may be set up, until it is
    unplugged. Administrators only. }
  SystemRequestApproveUsb4Device = 31;
  { PlatformValue: 1 to keep the clock to time servers (the timesync
    service, SNTP), 0 not to; remembered as TimeSync/Enabled, and the
    service started or stopped at once. Administrators only. }
  SystemRequestSetTimeSync = 32;
  { PlatformValue: 1 when the battery backed clock keeps local time (a
    machine that starts Windows too), 0 when it keeps UTC (the
    default); remembered as Time/HardwareClockLocalTime and given to
    the kernel as the clock's offset from UTC (CallHardwareClockOffset).
    Administrators only. }
  SystemRequestSetHardwareClockLocalTime = 33;
  { ProcessId: a device manager node's id; PlatformValue: the
    DeviceAction* to do to it (unbind, bind, rebind, restart, reset,
    eject); Text: the driver to bind (bind, rebind; "" for the best
    match), the reset's kind (flr, port, bus, none). Eject unmounts the
    volumes of its disks first (Sys.SafeRemoval). PlatformValue
    SystemDeviceRescan (ProcessId 0): the buses rescanned and the
    devices without a driver offered again. Disable (unbind), enable
    (bind with no driver named) and the power policy are kept for the
    next boots and journalled (Devices.DeviceSettings). Anyone may,
    without a password, eject a removable device, allow idle power-down
    and restart a failed device of a class they already control (sound,
    camera, input, Bluetooth, wireless network): what the Device
    Manager design's Permissions give the session's user. Never forced:
    an action the device manager refuses without force (the system
    volume's disk) is refused (ErrorBusy), as is one it refuses
    outright (ErrorNotPermitted); one that did not go through is
    ErrorIo. The Device Manager's actions. Administrators only. }
  SystemRequestDeviceAction = 34;
  { SystemRequestDeviceAction's PlatformValue for a rescan (no
    DeviceAction* has it). }
  SystemDeviceRescan = $100;
  { ... for undoing kept action ProcessId (0: the newest; Text "auto":
    an automatic undo, a provisional action not kept). }
  SystemDeviceUndo = $101;
  { ... for a driver tool's line in Text (ProcessId: the node for the
    trace ring and a health reporter): "load NAME", "reload-image
    NAME", "rollback NAME", "check NAME on|off", "inject NAME
    RULES|clear", "trace on|off|clear", "health VERB REPORTER"
    (Devices.PersistentActions.CarryOutDriverLine). Administrators
    only. }
  SystemDeviceDriverTools = $102;
  { Output: the output's number; PlatformValue: the route (AudioRoute*);
    Text: the equalizer in Audio.EqualizerDesign's text form ("on -3
    limit hp:100:0:0.71 ..."); FullName: the preset's name ("" for one
    made by hand). Given to the kernel and remembered for the output's
    hardware and route (Sound/Equalizer/IDENTITY/ROUTE). Anyone, as the
    volume. }
  SystemRequestSetEqualizer = 35;
  { ProcessId: a device manager node's id; PlatformValue: the
    ModuleAction* (unload, reload, rollback) for the module whose driver
    drives it (shared/Abi.Devices.inc). Refused (ErrorBusy) as
    the device manager refuses it, with its reason in the log; one that
    did not go through is ErrorIo. Device Manager's module actions.
    Administrators only. }
  SystemRequestModuleAction = 36;

  SystemFlagMuted = $01;
  SystemFlagAdministrator = $02;
  SystemFlagRemoveHome = $04;
  SystemFlagInterfaceUp = $08;
  SystemFlagOnline = $10;

  SystemNameCapacity = 32;
  SystemTextCapacity = 256;
  SystemPasswordCapacity = 128;
  { An interface's name, a method's ("static"), an address with its
    prefix ("255.255.255.255/32"), a domain name. }
  SystemInterfaceNameCapacity = 16;
  SystemMethodCapacity = 16;
  SystemAddressCapacity = 32;
  { An IPv6 address with its prefix ("ffff:...:ffff/128"). }
  SystemIpv6AddressCapacity = 48;
  SystemDomainCapacity = 64;

  { The group whose members are administrators. }
  AdministratorsGroupName = 'wheel';

type
  TSystemSettingsRequest = record
    Code: LongWord;
    Flags: LongWord;
    Output: LongWord;
    Volume: LongWord;
    Time: Int64;
    { A password proving the caller may ask (see above); empty for root
      and for the sound. }
    Authorization: array[0..SystemPasswordCapacity - 1] of Char;
    UserName: array[0..SystemNameCapacity - 1] of Char;
    FullName: array[0..SystemTextCapacity - 1] of Char;
    Password: array[0..SystemPasswordCapacity - 1] of Char;
    Text: array[0..SystemTextCapacity - 1] of Char;
    NetworkInterface: array[0..SystemInterfaceNameCapacity - 1] of Char;
    NetworkMethod: array[0..SystemMethodCapacity - 1] of Char;
    NetworkAddress: array[0..SystemAddressCapacity - 1] of Char;
    NetworkGateway: array[0..SystemAddressCapacity - 1] of Char;
    SearchDomain: array[0..SystemDomainCapacity - 1] of Char;
    NetworkIpv6Method: array[0..SystemMethodCapacity - 1] of Char;
    NetworkIpv6Address: array[0..SystemIpv6AddressCapacity - 1] of Char;
    NetworkIpv6Gateway: array[0..SystemIpv6AddressCapacity - 1] of Char;
    { The processors and scheduling (codes 15-22). }
    Profile: LongWord;
    MinimumLevel: LongWord;
    MaximumLevel: LongWord;
    ProcessorIndex: LongWord;
    GroupId: LongWord;
    Weight: LongWord;
    Policy: LongWord;
    Priority: LongWord;
    ProcessId: QWord;
    ThreadId: QWord;
    QuotaNanoseconds: QWord;
    PeriodNanoseconds: QWord;
    RuntimeNanoseconds: QWord;
    DeadlineNanoseconds: QWord;
    { The laptop's platform (codes 24-31). }
    PlatformValue: LongWord;
    Reserved: LongWord;
  end;

  TSystemSettingsReply = record
    { ErrorNone, or why not (ErrorAccessDenied: a wrong password;
      ErrorNotPermitted: not for this caller; ErrorExists, ErrorNotFound,
      ErrorInvalidArgument...). }
    Error: LongInt;
    Reserved: LongWord;
  end;

{ A request of Code, every other field empty. }
function NewSystemSettingsRequest(Code: LongWord): TSystemSettingsRequest;
{ Copies Text into one of the request's text fields (cut to fit). }
procedure SetRequestText(var Field: array of Char; const Text: string);
{ Sends Request and waits for the answer: the service's ErrorNone or
  refusal, or an error reaching it (ErrorNotFound: it does not run).
  The request's passwords are wiped afterwards. }
function AskSystemSettings(var Request: TSystemSettingsRequest): LongInt;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Sys.Errors,
  Sys.Objects;

const
  { Adding a user makes a home folder; a wrong password costs a pause. }
  ReplyTimeoutMilliseconds = 20000;

function NewSystemSettingsRequest(Code: LongWord): TSystemSettingsRequest;
begin
  FillMemory(@Result, SizeOf(Result), 0);
  Result.Code := Code;
end;

procedure SetRequestText(var Field: array of Char; const Text: string);
var
  Count: Integer;
begin
  Count := Length(Text);
  if Count > High(Field) then
    Count := High(Field);
  if Count > 0 then
    Move(Text[1], Field[0], Count);
  Field[Count] := #0;
end;

function AskSystemSettings(var Request: TSystemSettingsRequest): LongInt;
var
  Reply: TSystemSettingsReply;
  Channel: Int64;
  ReplyLength: QWord;
begin
  Channel := ConnectPort(SystemSettingsPortName);
  if Channel < 0 then
    Result := ErrorCodeOf(Channel)
  else
  begin
    Result := CallChannel(Channel, @Request, SizeOf(Request), @Reply, SizeOf(Reply), ReplyLength,
      ReplyTimeoutMilliseconds);
    CloseHandle(Channel);
    if (Result = ErrorNone) and (ReplyLength < SizeOf(Reply)) then
      Result := ErrorIo
    else if Result = ErrorNone then
      Result := Reply.Error;
  end;
  ZeroMemory(@Request.Authorization[0], SystemPasswordCapacity);
  ZeroMemory(@Request.Password[0], SystemPasswordCapacity);
end;

end.
