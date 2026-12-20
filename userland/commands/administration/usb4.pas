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
  usb4 - USB4 and Thunderbolt: host interfaces, devices and tunnels

  usb4                 every domain (host interface), its routers (the
                       host's own, each dock, display or drive) and
                       its tunnels (USB3, PCIe, DisplayPort)
  usb4 -v              the same, with the host interface's counters and
                       each router's UID, adapters and DROM ids
  usb4 policy          when tunnels are set up: never, ask (the default:
                       USB3 and DisplayPort at once, PCIe once a device
                       is approved) or always
  usb4 policy NAME     sets it, remembered for the next boot
                       (Devices/Usb4Tunnels); an administrator's
                       password is asked for
  usb4 approve [UID]   lets the device with UID (as usb4 -v shows) have
                       its PCIe tunnel until it is unplugged; without a
                       UID every device connected now

  The kernel option usb4tunnels=never|ask|always overrides the kept
  policy; usb4=off leaves the host interfaces alone.
}
program usb4;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Usb4,
  Sys.SystemSettings,
  Util.CommandLine,
  Util.Messages,
  Sys.Streams,
  Util.SystemRequests;

const
  Usage = 'Usage: usb4 [-v] | usb4 policy [never|ask|always] | usb4 approve [UID]'#10 +
    'Show USB4 and Thunderbolt domains, devices and tunnels; set when tunnels are made; approve a device.'#10;
  OptionVerbose = 1;

var
  Verbose: Boolean;

procedure Line(const Text: string);
begin
  PrintStringLine(Text);
end;

function TextOf(const Field: array of Char): string;
begin
  Result := string(PChar(@Field[0]));
end;

procedure ShowDomain(constref Domain: TAbiUsb4Domain);
begin
  Line(Format('Domain %d: %.4x:%.4x at %.4x:%.2x:%.2x.%d, %s', [Domain.Domain, Domain.VendorId,
    Domain.DeviceId, Domain.PciSegment, Domain.PciBus, Domain.PciDevice, Domain.PciFunction,
    Usb4DomainStateText(Domain.State)]));
  if TextOf(Domain.StatusText) <> '' then
    Line('  ' + TextOf(Domain.StatusText));
  Line(Format('  firmware handover: %s; tunneling allowed: %s', [Usb4HandoverText(Domain.Handover),
    Usb4ControlsText(Domain.GrantedControls)]));
  Line('  tunnel policy: ' + Usb4PolicyText(Domain.Policy) + ' - ' + Usb4PolicyMeaning(Domain.Policy));
  if Verbose then
  begin
    Line(Format('  host interface: version %d, %d hops, rings of %d frames of %d bytes, %s, power: %s',
      [Domain.InterfaceVersion, Domain.HopCount, Domain.RingSize, Domain.FrameBytes,
      TextOf(Domain.InterruptKind), TextOf(Domain.PowerText)]));
    Line(Format('  interrupts %d, frames sent %d, received %d, damaged %d', [Domain.Interrupts,
      Domain.FramesSent, Domain.FramesReceived, Domain.FramesDamaged]));
    Line(Format('  requests %d, retried %d, failed %d', [Domain.Requests, Domain.Retries, Domain.Failures]));
  end;
end;

procedure ShowRouter(constref Router: TAbiUsb4Router);
var
  Text: string;
begin
  Text := StringOfChar(' ', 2 + 2 * Router.Depth);
  if Router.Depth = 0 then
    Text := Text + 'host router '
  else
    Text := Text + 'router ' + Usb4RouteText(Router.Route) + ' ';
  Text := Text + Usb4RouterName(Router) + ', ' + Usb4VersionText(Router);
  if Router.Depth > 0 then
    Text := Text + ', link ' + Usb4LinkText(Router);
  if Router.PciePending <> 0 then
    Text := Text + ', PCIe waits for approval';
  Line(Text);
  if Verbose then
    Line(Format('%s  UID %s, %.4x:%.4x, DROM %.4x:%.4x, %d adapters, upstream %d',
      [StringOfChar(' ', 2 + 2 * Router.Depth), Usb4UidText(Router.Uid), Router.VendorId, Router.DeviceId,
      Router.DromVendorId, Router.DromProductId, Router.AdapterCount, Router.UpstreamAdapter]));
end;

procedure ShowTunnel(constref Tunnel: TAbiUsb4Tunnel);
var
  Text: string;
begin
  Text := Format('  %s tunnel %s/%d -> %s/%d: %s', [Usb4TunnelKindText(Tunnel.Kind),
    Usb4RouteText(Tunnel.SourceRoute), Tunnel.SourceAdapter, Usb4RouteText(Tunnel.TargetRoute),
    Tunnel.TargetAdapter, Usb4TunnelStateText(Tunnel.State)]);
  if Tunnel.Kind = Usb4TunnelDisplayPort then
    Text := Text + Format(', %d Mb/s x%d', [Tunnel.DpRate, Tunnel.DpLanes]);
  if (Tunnel.BandwidthDown > 0) or (Tunnel.BandwidthUp > 0) then
    Text := Text + Format(', %d/%d Mb/s down/up', [Tunnel.BandwidthDown, Tunnel.BandwidthUp]);
  if TextOf(Tunnel.Note) <> '' then
    Text := Text + ' (' + TextOf(Tunnel.Note) + ')';
  Line(Text);
end;

procedure ShowAll;
var
  Snapshot: TUsb4Snapshot;
  Domain: Integer;
  Index: Integer;
  Count: Integer;
begin
  Snapshot := ReadUsb4Snapshot;
  if Length(Snapshot.Domains) = 0 then
  begin
    Line('No USB4 or Thunderbolt host interface (or usb4=off).');
    Exit;
  end;
  for Domain := 0 to High(Snapshot.Domains) do
  begin
    ShowDomain(Snapshot.Domains[Domain]);
    for Index := 0 to High(Snapshot.Routers) do
      if Snapshot.Routers[Index].Domain = Snapshot.Domains[Domain].Domain then
        ShowRouter(Snapshot.Routers[Index]);
    Count := 0;
    for Index := 0 to High(Snapshot.Tunnels) do
      if Snapshot.Tunnels[Index].Domain = Snapshot.Domains[Domain].Domain then
      begin
        ShowTunnel(Snapshot.Tunnels[Index]);
        Inc(Count);
      end;
    if Count = 0 then
      Line('  no tunnels');
  end;
end;

procedure ShowPolicy;
var
  Snapshot: TUsb4Snapshot;
begin
  Snapshot := ReadUsb4Snapshot;
  if Length(Snapshot.Domains) = 0 then
    Line('No USB4 or Thunderbolt host interface.')
  else
    Line(Usb4PolicyText(Snapshot.Domains[0].Policy) + ' - ' + Usb4PolicyMeaning(Snapshot.Domains[0].Policy));
end;

procedure SetPolicy(const Name: string);
var
  Policy: LongWord;
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  if not ParseUsb4Policy(Name, Policy) then
    FailWithUsageHint(Format('unknown policy ''%s'' (never, ask or always)', [Name]));
  Request := NewSystemSettingsRequest(SystemRequestSetUsb4Policy);
  Request.PlatformValue := Policy;
  Error := SendSystemRequest(Request, True);
  if Error <> ErrorNone then
    FailWithError(1, Error, 'cannot set the USB4 tunnel policy');
  ShowPolicy;
end;

procedure Approve(const UidText: string);
var
  Uid: QWord;
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  if (UidText <> '') and not ParseUsb4Uid(UidText, Uid) then
    FailWithUsageHint(Format('''%s'' is not a UID (16 hex digits, as usb4 -v shows)', [UidText]));
  Request := NewSystemSettingsRequest(SystemRequestApproveUsb4Device);
  SetRequestText(Request.Text, UidText);
  Error := SendSystemRequest(Request, True);
  if Error = ErrorNotFound then
    Fail(1, 'no connected USB4 device has that UID');
  if Error <> ErrorNone then
    FailWithError(1, Error, 'cannot approve the device');
  Line('Approved; its PCIe tunnel is set up in a moment (usb4 shows it).');
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
begin
  Verbose := False;
  CommandLine := TCommandLine.Create([CommandOption('v', 'verbose', False, OptionVerbose)], Usage);
  while CommandLine.NextOption(Code, Value) do
    if Code = OptionVerbose then
      Verbose := True;
  if CommandLine.OperandCount = 0 then
    ShowAll
  else if CommandLine.Operands[0] = 'policy' then
  begin
    if CommandLine.OperandCount > 2 then
      FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[2]]));
    if CommandLine.OperandCount = 2 then
      SetPolicy(CommandLine.Operands[1])
    else
      ShowPolicy;
  end
  else if CommandLine.Operands[0] = 'approve' then
  begin
    if CommandLine.OperandCount > 2 then
      FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[2]]));
    if CommandLine.OperandCount = 2 then
      Approve(CommandLine.Operands[1])
    else
      Approve('');
  end
  else
    FailWithUsageHint(Format('unknown command ''%s''', [CommandLine.Operands[0]]));
end.
