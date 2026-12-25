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
  The system settings service's part in the Device Manager's actions
  (SystemRequestDeviceAction): an administrator's disable, enable,
  restart or rebind of a device, done as root through /dev/devices
  (ControlDevicesAction). Never forced; checking mode's cycling is not
  offered. Logged:
    [systemsettings] device 12 restart: done, 0 leaks
}
unit SystemSettings.Devices;

{$mode objfpc}
{$H+}

interface

uses
  Sys.SystemSettings;

function DeviceActionRequest(const Request: TSystemSettingsRequest): LongInt;
{ SystemRequestModuleAction: the module of a device's driver unloaded,
  reloaded or rolled back, as root (ControlDevicesModuleAction). }
function ModuleActionRequest(const Request: TSystemSettingsRequest): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Errors,
  SystemSettings.Report;

{$include PendingControlAbi.inc}

const
  DeviceManagerPath = '/dev/devices';

function ActionName(Action: LongWord): string;
begin
  case Action of
    DeviceActionUnbind: Result := 'unbind';
    DeviceActionBind: Result := 'bind';
    DeviceActionRebind: Result := 'rebind';
    DeviceActionRestart: Result := 'restart';
    DeviceActionPowerPolicy: Result := 'power policy';
  else
    Result := 'action ' + IntToStr(Action);
  end;
end;

function DeviceActionRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Action: TAbiDeviceAction;
  Handle: Int64;
  Answer: Int64;
begin
  if (Request.ProcessId = 0) or not (Request.PlatformValue in [DeviceActionUnbind, DeviceActionBind,
     DeviceActionRebind, DeviceActionRestart, DeviceActionPowerPolicy]) then
    Exit(ErrorInvalidArgument);
  FillChar(Action, SizeOf(Action), 0);
  Action.NodeId := Request.ProcessId;
  Action.Action := Request.PlatformValue;
  { The power policy: "auto" allows idle power-down, "on" forbids it. }
  if Request.PlatformValue = DeviceActionPowerPolicy then
  begin
    if StrPas(PChar(@Request.Text[0])) = 'auto' then
      Action.Count := DevicePowerPolicyAllowIdle
    else if StrPas(PChar(@Request.Text[0])) = 'on' then
      Action.Count := DevicePowerPolicyForbidIdle
    else
      Exit(ErrorInvalidArgument);
  end
  else
    StrPLCopy(PChar(@Action.Driver[0]), StrPas(PChar(@Request.Text[0])), SizeOf(Action.Driver) - 1);
  Handle := KernelOpen(DeviceManagerPath, OpenRead);
  if Handle < 0 then
    Exit(ErrorNotFound);
  Answer := KernelControlHandleWithData(Handle, ControlDevicesAction, @Action, SizeOf(Action),
    ControlDataIn or ControlDataOut);
  KernelClose(Handle);
  if Answer < 0 then
    Exit(ErrorCodeOf(Answer));
  if Action.Done <> 0 then
  begin
    Say(Format('device %d %s: done, %d leaks', [Request.ProcessId, ActionName(Action.Action), Action.Leaks]));
    Exit(ErrorNone);
  end;
  Say(Format('device %d %s: not done: %s', [Request.ProcessId, ActionName(Action.Action),
    StrPas(PChar(@Action.Reason[0]))]));
  case Action.Severity of
    DeviceImpactForcedOnly: Result := ErrorBusy;
    DeviceImpactRefused: Result := ErrorNotPermitted;
  else
    Result := ErrorIo;
  end;
end;

function ModuleActionRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Action: TAbiModuleAction;
  Handle: Int64;
  Answer: Int64;
begin
  if (Request.ProcessId = 0) or not (Request.PlatformValue in [ModuleActionUnload, ModuleActionReload,
     ModuleActionRollback]) then
    Exit(ErrorInvalidArgument);
  FillChar(Action, SizeOf(Action), 0);
  Action.Action := Request.PlatformValue;
  Action.Flags := ModuleActionOfNode;
  Action.Count := LongWord(Request.ProcessId);
  Handle := KernelOpen(DeviceManagerPath, OpenRead);
  if Handle < 0 then
    Exit(ErrorNotFound);
  Answer := KernelControlHandleWithData(Handle, ControlDevicesModuleAction, @Action, SizeOf(Action),
    ControlDataIn or ControlDataOut);
  KernelClose(Handle);
  if Answer < 0 then
    Exit(ErrorCodeOf(Answer));
  Say(Format('module %s of device %d, action %d: outcome %d %s', [StrPas(PChar(@Action.Name[0])), Request.ProcessId,
    Action.Action, Action.Outcome, StrPas(PChar(@Action.Reason[0]))]));
  case Action.Outcome of
    ModuleOutcomeDone, ModuleOutcomeKept: Result := ErrorNone;
    ModuleOutcomeRefused, ModuleOutcomeNotLoaded: Result := ErrorBusy;
  else
    Result := ErrorIo;
  end;
end;

end.
