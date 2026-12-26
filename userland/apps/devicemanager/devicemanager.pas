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
  devicemanager - the machine's devices, in a window

  devicemanager [--from PATH] [--view type|connection|resource] [--attention]
                [--timeline-kind KIND] [--timeline-severity LEVEL] [--earlier-boots]
                [--page overview|identifiers|resources|driver|log|details]
                [--act disable|enable|restart|rebind] [DEVICE]

  The devices on the left in one of three views - by type (the class
  groups: display, network, sound, storage, input...), by connection
  (the buses and what is on each: PCI bridges, USB hubs, the ACPI
  namespace, I2C controllers) or by resource (memory, I/O ports,
  interrupts with their counts and owners, bus numbers) - and the one
  chosen on the right: its name and status, and the pages Overview,
  Identifiers, Resources (with interrupt rates), Driver, Log (the kernel
  log's lines about it) and Details (its configuration space,
  descriptors or EDID decoded). Each device's state shows at a glance
  (a mark over its picture: waiting, failed, disabled, no driver; the
  state after its name; a device not connected greyed), the Driver page
  says why this driver (the rule, its rank, every candidate and what
  came of it) or what the device waits for, and the timeline along the
  bottom has the device manager's events of this boot. The window
  follows the event stream: devices appear and go as they are plugged
  in and out. A search box, "Needs attention" (waiting, failed,
  disabled, no driver) and "Hidden devices" (empty buses, devices not
  connected now) filter the tree. Report writes the hardware report
  with the devices into a folder, serial numbers and addresses replaced
  unless asked to keep them. The Action menu disables, enables,
  restarts or rebinds the device chosen, after showing what that
  affects (DeviceManager.Actions; stage M3 of
  docs/architecture/driver-framework-device-manager.md).

  --attention starts with only the devices that need attention;
  --timeline-kind, --timeline-severity and --earlier-boots set the
  timeline's filter (Devices.Timeline's kinds: hotplug, binding, waits,
  power, failures, firmware, drivers, configuration, classes, other;
  severities info, notice, warning, error). The running system's
  devices come with the boots the driver service kept: devices not
  connected now under Hidden devices, their events under Earlier boots. --from
  reads a recording (devices record) instead of the running
  system; DEVICE (an identifier such as pci/0000:00:1f.3) is chosen at
  start, and --act does that action to it as the Action menu would
  (the tests' way in).

  Prints what happens, a line each: "devicemanager: devices N interrupts
  N" and "generation N timeline N" after each reading, "view KEY", "page
  KEY", "chose ID", "timeline FILTER shown N" (the timeline's filter
  and how many events it shows), "status ID STATUS CODE: REASON", "search TEXT",
  "filter attention on|off hidden on|off", the actions' lines
  (DeviceManager.Actions: "action KEY ID SEVERITY affected N users N",
  then done, not done, refused or cancelled), "event KIND NODE DRIVER" for
  each event of the stream, "updated generation N" (read again after
  events) or "resync generation N" (after events were lost), "report
  FOLDER", "place NAME X Y" (the tree, the search box, the attention
  box, the details, the Copy and Report buttons, the timeline, the view
  buttons, screen pixels) and "exit".

  --say-page also prints the page shown, a line each ("page-line TEXT",
  then "page-end"); --answer TEXT is what a question the action asks
  (a module's name, fault injection rules) is answered with.

  The units are in userland/apps/devicemanager: DeviceManager.MainWindow,
  DeviceManager.Actions, DeviceManager.DriverActions,
  DeviceManager.DeviceTreePane, DeviceManager.DetailPane,
  DeviceManager.TimelinePane and DeviceManager.Output; the devices and
  the pages' texts (Devices.DevicePages) come from libdevices
  (userland/lib/devices).
}
program DeviceManager;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Devices.Model,
  Devices.Source,
  Devices.Views,
  Devices.Contents,
  Devices.Timeline,
  Devices.DevicePages,
  DeviceManager.Actions,
  DeviceManager.DriverActions,
  DeviceManager.Output,
  DeviceManager.MainWindow;

var
  Window: TDeviceManagerWindow;
  Source: TDeviceSource;
  View: TDeviceView;
  Page: TDevicePage;
  DeviceId: string;
  FromPath: string;
  Attention: Boolean;
  Index: Integer;
  Argument: string;
  Candidate: TDeviceView;
  PageCandidate: TDevicePage;
  ActKey: string;
  ActKind: TDeviceManagerAction;
  KindGroup: TEventKindGroup;
  TimelineKind: Integer;
  TimelineSeverity: TEventSeverity;
  EarlierBoots: Boolean;
begin
  TimelineKind := -1;
  TimelineSeverity := SeverityInformation;
  EarlierBoots := False;
  ActKey := '';
  View := ViewByType;
  Page := PageOverview;
  DeviceId := '';
  FromPath := '';
  Attention := False;
  Index := 1;
  while Index <= ParamCount do
  begin
    Argument := ParamStr(Index);
    if (Argument = '--from') and (Index < ParamCount) then
    begin
      Inc(Index);
      FromPath := ParamStr(Index);
    end
    else if (Argument = '--view') and (Index < ParamCount) then
    begin
      Inc(Index);
      for Candidate := Low(TDeviceView) to High(TDeviceView) do
        if ViewKey(Candidate) = ParamStr(Index) then
          View := Candidate;
    end
    else if (Argument = '--page') and (Index < ParamCount) then
    begin
      Inc(Index);
      for PageCandidate := Low(TDevicePage) to High(TDevicePage) do
        if DevicePageKeys[PageCandidate] = ParamStr(Index) then
          Page := PageCandidate;
    end
    else if (Argument = '--act') and (Index < ParamCount) then
    begin
      Inc(Index);
      ActKey := ParamStr(Index);
    end
    else if (Argument = '--timeline-kind') and (Index < ParamCount) then
    begin
      Inc(Index);
      if ReadEventKindGroup(ParamStr(Index), KindGroup) then
        TimelineKind := Ord(KindGroup);
    end
    else if (Argument = '--timeline-severity') and (Index < ParamCount) then
    begin
      Inc(Index);
      ReadEventSeverity(ParamStr(Index), TimelineSeverity);
    end
    else if Argument = '--earlier-boots' then
      EarlierBoots := True
    else if Argument = '--say-page' then
      SayPageLines := True
    else if (Argument = '--answer') and (Index < ParamCount) then
    begin
      Inc(Index);
      GivenAnswer := ParamStr(Index);
    end
    else if Argument = '--attention' then
      Attention := True
    else
      DeviceId := Argument;
    Inc(Index);
  end;
  if FromPath <> '' then
    Source := OpenRecordedSource(FromPath)
  else
    Source := OpenDeviceSource;
  Window := TDeviceManagerWindow.Create(Source);
  Window.LiveSystem := FromPath = '';
  Window.SetTimelineFilter(TimelineKind, TimelineSeverity, EarlierBoots);
  Window.Show;
  Window.Start(View, DeviceId, Page, Attention);
  if ActKey = 'undo' then
    Window.UndoAction(0)
  else if (ActKey <> '') and ActionOfKey(ActKey, ActKind) then
    Window.ActOnChosen(ActKind);
  RunMessageLoop;
  Window.Free;
end.
