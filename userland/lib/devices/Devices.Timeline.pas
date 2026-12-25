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
  The timeline's kinds and severities and its filter, for the Device
  Manager's timeline pane and devices timeline alike (the design's
  "The event timeline": by device, by driver, by kind, by severity, by
  time, and across the boots the driver service kept).

  Kinds group the device manager's event kinds as a person asks about
  them:

    hotplug        added, removed, part-arrived, part-lost
    binding        bound, unbound, state, driver-stopped
    waits          waiting, waiting-ended
    power          power
    failures       start-failed, failure, recovery, hardware-error,
                   ledger-leak, check-failed
    firmware       firmware-requested, firmware-answered
    drivers        driver-loaded, driver-unloaded
    configuration  configuration, action, property
    classes        the class devices' events
    other          events-lost and anything newer

  Severity: error (a start failed, a failure, a hardware error, a
  leak, a node left failed), warning (a wait, a recovery step, events
  lost, a part lost, a node left restarting or with a warning), notice
  (arrivals and departures, bindings, loads, actions and configuration,
  a node left disabled), information (the rest).
}
unit Devices.Timeline;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

type
  TEventKindGroup = (KindHotPlug, KindBinding, KindWaits, KindPower, KindFailures, KindFirmware, KindDrivers,
    KindConfiguration, KindClasses, KindOther);
  TEventKindGroups = set of TEventKindGroup;
  TEventSeverity = (SeverityInformation, SeverityNotice, SeverityWarning, SeverityError);

  TTimelineFilter = record
    { Empty: every kind. }
    Kinds: TEventKindGroups;
    MinimumSeverity: TEventSeverity;
    { '' every device, else this one and those below it. }
    NodeId: string;
    { '' every driver. }
    Driver: string;
    { This boot's events after this many milliseconds since start (0:
      all). }
    SinceMilliseconds: QWord;
    { The earlier boots' events too (newest boot first), or only the
      boot numbered OnlyBoot (0: no such limit; -1: this one only). }
    EarlierBoots: Boolean;
    OnlyBoot: Integer;
  end;

function EventKindGroupOf(const Kind: string): TEventKindGroup;
function EventKindGroupKey(Group: TEventKindGroup): string;
function EventKindGroupName(Group: TEventKindGroup): string;
function EventSeverityOf(Event: TDeviceEvent): TEventSeverity;
function EventSeverityKey(Severity: TEventSeverity): string;
function EventSeverityName(Severity: TEventSeverity): string;
function ReadEventKindGroup(const Key: string; out Group: TEventKindGroup): Boolean;
function ReadEventSeverity(const Key: string; out Severity: TEventSeverity): Boolean;
{ Every kind, warnings and errors included: no limit. }
function DefaultTimelineFilter: TTimelineFilter;
function EventPasses(Tree: TDeviceTree; Event: TDeviceEvent; constref Filter: TTimelineFilter): Boolean;
{ The timeline as lines, newest first: this boot's events, then (with
  Filter.EarlierBoots or Filter.OnlyBoot) each earlier boot under a line
  naming it. Returns how many events it shows. }
function TimelineLines(Tree: TDeviceTree; constref Filter: TTimelineFilter; Lines: TStrings): Integer;
{ "boot 12, started 2026-12-25 10:04:31" }
function BootTitle(constref Boot: TDeviceBootInfo): string;

implementation

uses
  SysUtils,
  Devices.ManagerOutput;

const
  KindKeys: array[TEventKindGroup] of string = ('hotplug', 'binding', 'waits', 'power', 'failures', 'firmware',
    'drivers', 'configuration', 'classes', 'other');
  KindNames: array[TEventKindGroup] of string = ('Hot plug', 'Binding', 'Waits', 'Power', 'Failures and recovery',
    'Firmware', 'Driver modules', 'Configuration and actions', 'Class devices', 'Other');
  SeverityKeys: array[TEventSeverity] of string = ('info', 'notice', 'warning', 'error');
  SeverityNames: array[TEventSeverity] of string = ('Information', 'Notice', 'Warning', 'Error');

function EventKindGroupOf(const Kind: string): TEventKindGroup;
begin
  if (Kind = 'added') or (Kind = 'removed') or (Kind = 'part-arrived') or (Kind = 'part-lost') then
    Result := KindHotPlug
  else if (Kind = 'bound') or (Kind = 'unbound') or (Kind = 'state') or (Kind = 'driver-stopped') then
    Result := KindBinding
  else if (Kind = 'waiting') or (Kind = 'waiting-ended') then
    Result := KindWaits
  else if Kind = 'power' then
    Result := KindPower
  else if (Kind = 'start-failed') or (Kind = 'failure') or (Kind = 'recovery') or (Kind = 'hardware-error') or
     (Kind = 'ledger-leak') or (Kind = 'check-failed') then
    Result := KindFailures
  else if (Kind = 'firmware-requested') or (Kind = 'firmware-answered') then
    Result := KindFirmware
  else if (Kind = 'driver-loaded') or (Kind = 'driver-unloaded') then
    Result := KindDrivers
  else if (Kind = 'configuration') or (Kind = 'action') or (Kind = 'property') then
    Result := KindConfiguration
  else if Copy(Kind, 1, 6) = 'class-' then
    Result := KindClasses
  else
    Result := KindOther;
end;

function EventKindGroupKey(Group: TEventKindGroup): string;
begin
  Result := KindKeys[Group];
end;

function EventKindGroupName(Group: TEventKindGroup): string;
begin
  Result := KindNames[Group];
end;

function EventSeverityOf(Event: TDeviceEvent): TEventSeverity;
var
  Kind: string;
begin
  Kind := Event.Kind;
  if (Kind = 'start-failed') or (Kind = 'failure') or (Kind = 'hardware-error') or (Kind = 'ledger-leak') or
     (Kind = 'check-failed') or (Event.Status = StatusFailed) then
    Result := SeverityError
  else if (Kind = 'waiting') or (Kind = 'recovery') or (Kind = 'events-lost') or (Kind = 'part-lost') or
     (Event.Status in [StatusRestarting, StatusWarning]) then
    Result := SeverityWarning
  else if (Kind = 'added') or (Kind = 'removed') or (Kind = 'bound') or (Kind = 'unbound') or
     (Kind = 'driver-loaded') or (Kind = 'driver-unloaded') or (Kind = 'configuration') or (Kind = 'action') or
     (Event.Status = StatusDisabled) then
    Result := SeverityNotice
  else
    Result := SeverityInformation;
end;

function EventSeverityKey(Severity: TEventSeverity): string;
begin
  Result := SeverityKeys[Severity];
end;

function EventSeverityName(Severity: TEventSeverity): string;
begin
  Result := SeverityNames[Severity];
end;

function ReadEventKindGroup(const Key: string; out Group: TEventKindGroup): Boolean;
var
  Candidate: TEventKindGroup;
begin
  Group := KindOther;
  for Candidate := Low(TEventKindGroup) to High(TEventKindGroup) do
    if SameText(KindKeys[Candidate], Key) then
    begin
      Group := Candidate;
      Exit(True);
    end;
  Result := False;
end;

function ReadEventSeverity(const Key: string; out Severity: TEventSeverity): Boolean;
var
  Candidate: TEventSeverity;
begin
  Severity := SeverityInformation;
  for Candidate := Low(TEventSeverity) to High(TEventSeverity) do
    if SameText(SeverityKeys[Candidate], Key) or (SameText(Key, 'warnings') and (Candidate = SeverityWarning)) or
       (SameText(Key, 'errors') and (Candidate = SeverityError)) then
    begin
      Severity := Candidate;
      Exit(True);
    end;
  Result := False;
end;

function DefaultTimelineFilter: TTimelineFilter;
begin
  Result := Default(TTimelineFilter);
  Result.Kinds := [];
  Result.MinimumSeverity := SeverityInformation;
end;

function EventPasses(Tree: TDeviceTree; Event: TDeviceEvent; constref Filter: TTimelineFilter): Boolean;
begin
  Result := False;
  if (Filter.Kinds <> []) and not (EventKindGroupOf(Event.Kind) in Filter.Kinds) then
    Exit;
  if EventSeverityOf(Event) < Filter.MinimumSeverity then
    Exit;
  if (Filter.Driver <> '') and not SameText(Event.Driver, Filter.Driver) then
    Exit;
  if (Event.Boot = 0) and (Filter.SinceMilliseconds > 0) and (Event.Time < Filter.SinceMilliseconds) then
    Exit;
  Result := EventConcerns(Tree, Event, Filter.NodeId);
end;

function BootTitle(constref Boot: TDeviceBootInfo): string;
begin
  Result := Format('boot %d', [Boot.Number]);
  if Boot.Started <> '' then
    Result := Result + ', started ' + Boot.Started;
end;

function TimelineLines(Tree: TDeviceTree; constref Filter: TTimelineFilter; Lines: TStrings): Integer;
var
  Index: Integer;
  BootIndex: Integer;
  Boot: TDeviceBootInfo;
  Event: TDeviceEvent;
  Heading: Boolean;
begin
  Result := 0;
  if Filter.OnlyBoot <= 0 then
    for Index := Tree.EventCount - 1 downto 0 do
      if EventPasses(Tree, Tree.Event(Index), Filter) then
      begin
        Lines.Add(EventLine(Tree.Event(Index)));
        Inc(Result);
      end;
  if not Filter.EarlierBoots and (Filter.OnlyBoot <= 0) then
    Exit;
  for BootIndex := 0 to High(Tree.EarlierBoots) do
  begin
    Boot := Tree.EarlierBoots[BootIndex];
    if (Filter.OnlyBoot > 0) and (Boot.Number <> Filter.OnlyBoot) then
      Continue;
    Heading := False;
    for Index := Tree.EarlierEvents.Count - 1 downto 0 do
    begin
      Event := TDeviceEvent(Tree.EarlierEvents[Index]);
      if (Event.Boot <> Boot.Number) or not EventPasses(Tree, Event, Filter) then
        Continue;
      if not Heading then
      begin
        Lines.Add('--- ' + BootTitle(Boot) + ' ---');
        Heading := True;
      end;
      Lines.Add(EventLine(Event));
      Inc(Result);
    end;
  end;
end;

end.
