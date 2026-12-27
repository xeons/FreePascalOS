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
  USB4 and Thunderbolt as the kernel's connection manager has them
  (HardwareDataUsb4Domain, ...Router, ...Tunnel): the host interfaces
  (domains), the routers (the host's own and each dock, display or
  drive), the tunnels, and the words for them. Anyone may read them;
  changing the policy or approving a device goes through the system
  settings service (codes 30 and 31 of Sys.SystemSettings).
}
unit Sys.Usb4;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

const
  Usb4PolicyNames: array[Usb4TunnelPolicyNever..Usb4TunnelPolicyAlways] of string = ('never', 'ask', 'always');

type
  TUsb4Domains = array of TAbiUsb4Domain;
  TUsb4Routers = array of TAbiUsb4Router;
  TUsb4Tunnels = array of TAbiUsb4Tunnel;

  { Everything at once. }
  TUsb4Snapshot = record
    Domains: TUsb4Domains;
    Routers: TUsb4Routers;
    Tunnels: TUsb4Tunnels;
  end;

function ReadUsb4Snapshot: TUsb4Snapshot;

{ "never", "ask", "always" to Usb4TunnelPolicy*; False if not one. }
function ParseUsb4Policy(const Name: string; out Policy: LongWord): Boolean;
function Usb4PolicyText(Policy: LongWord): string;
{ The policy explained in a sentence. }
function Usb4PolicyMeaning(Policy: LongWord): string;
function Usb4DomainStateText(State: LongWord): string;
function Usb4HandoverText(Handover: LongWord): string;
{ "USB3 DisplayPort PCIe inter-domain" (bits 0-3), "none". }
function Usb4ControlsText(Controls: LongWord): string;
function Usb4TunnelKindText(Kind: LongWord): string;
function Usb4TunnelStateText(State: LongWord): string;
{ A UID as 16 hex digits, and back (with or without "0x"). }
function Usb4UidText(Uid: QWord): string;
function ParseUsb4Uid(const Text: string; out Uid: QWord): Boolean;
{ A route as hex ("0" the host router, "1", "301"...). }
function Usb4RouteText(Route: QWord): string;
{ "Vendor Device" from the DROM, or the ids when it had no names. }
function Usb4RouterName(constref Router: TAbiUsb4Router): string;
{ "Gen 3 x2 (40 Gb/s)", "-" for the host router. }
function Usb4LinkText(constref Router: TAbiUsb4Router): string;
{ "USB4 v1", "Thunderbolt 3". }
function Usb4VersionText(constref Router: TAbiUsb4Router): string;

implementation

uses
  Sys.HardwareData;

const
  MaximumItems = 256;

function ReadUsb4Snapshot: TUsb4Snapshot;
var
  Domain: TAbiUsb4Domain;
  Router: TAbiUsb4Router;
  Tunnel: TAbiUsb4Tunnel;
  Index: Integer;
begin
  Result.Domains := nil;
  Result.Routers := nil;
  Result.Tunnels := nil;
  Index := 0;
  while (Index < MaximumItems) and
    (ReadHardwareRecord(HardwareDataUsb4Domain, Index, Domain, SizeOf(Domain)) = ErrorNone) do
  begin
    SetLength(Result.Domains, Length(Result.Domains) + 1);
    Result.Domains[High(Result.Domains)] := Domain;
    Inc(Index);
  end;
  Index := 0;
  while (Index < MaximumItems) and
    (ReadHardwareRecord(HardwareDataUsb4Router, Index, Router, SizeOf(Router)) = ErrorNone) do
  begin
    SetLength(Result.Routers, Length(Result.Routers) + 1);
    Result.Routers[High(Result.Routers)] := Router;
    Inc(Index);
  end;
  Index := 0;
  while (Index < MaximumItems) and
    (ReadHardwareRecord(HardwareDataUsb4Tunnel, Index, Tunnel, SizeOf(Tunnel)) = ErrorNone) do
  begin
    SetLength(Result.Tunnels, Length(Result.Tunnels) + 1);
    Result.Tunnels[High(Result.Tunnels)] := Tunnel;
    Inc(Index);
  end;
end;

function ParseUsb4Policy(const Name: string; out Policy: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := Low(Usb4PolicyNames) to High(Usb4PolicyNames) do
    if SameText(Name, Usb4PolicyNames[Index]) then
    begin
      Policy := Index;
      Exit(True);
    end;
  Policy := Usb4TunnelPolicyAsk;
  Result := False;
end;

function Usb4PolicyText(Policy: LongWord): string;
begin
  if Policy <= Usb4TunnelPolicyAlways then
    Result := Usb4PolicyNames[Policy]
  else
    Result := 'unknown';
end;

function Usb4PolicyMeaning(Policy: LongWord): string;
begin
  case Policy of
    Usb4TunnelPolicyNever: Result := 'Devices are listed but nothing is tunneled.';
    Usb4TunnelPolicyAlways: Result := 'USB, displays and PCIe devices are tunneled as soon as they are plugged in.';
  else
    Result := 'USB and displays are tunneled at once; PCIe devices wait for approval.';
  end;
end;

function Usb4DomainStateText(State: LongWord): string;
begin
  case State of
    Usb4DomainStarting: Result := 'starting';
    Usb4DomainRunning: Result := 'running';
    Usb4DomainLeftToFirmware: Result := 'left to the firmware';
    Usb4DomainFailed: Result := 'failed';
    Usb4DomainDisabled: Result := 'off';
    Usb4DomainStopped: Result := 'stopped';
  else
    Result := 'unknown';
  end;
end;

function Usb4HandoverText(Handover: LongWord): string;
begin
  case Handover of
    Usb4HandoverNoAcpi: Result := 'no ACPI';
    Usb4HandoverNoOsc: Result := 'no _OSC';
    Usb4HandoverRefused: Result := 'refused by the firmware';
    Usb4HandoverUsb4OscFailed: Result := 'USB4 _OSC failed';
    Usb4HandoverGranted: Result := 'granted';
  else
    Result := 'unknown';
  end;
end;

function Usb4ControlsText(Controls: LongWord): string;
begin
  Result := '';
  if (Controls and 1) <> 0 then
    Result := Result + ' USB3';
  if (Controls and 2) <> 0 then
    Result := Result + ' DisplayPort';
  if (Controls and 4) <> 0 then
    Result := Result + ' PCIe';
  if (Controls and 8) <> 0 then
    Result := Result + ' inter-domain';
  if Result = '' then
    Result := 'none'
  else
    Delete(Result, 1, 1);
end;

function Usb4TunnelKindText(Kind: LongWord): string;
begin
  case Kind of
    Usb4TunnelPcie: Result := 'PCIe';
    Usb4TunnelUsb3: Result := 'USB3';
    Usb4TunnelDisplayPort: Result := 'DisplayPort';
  else
    Result := 'unknown';
  end;
end;

function Usb4TunnelStateText(State: LongWord): string;
begin
  case State of
    Usb4TunnelPlanned: Result := 'planned';
    Usb4TunnelWaitingForDisplay: Result := 'waiting for the display';
    Usb4TunnelActive: Result := 'active';
    Usb4TunnelFailed: Result := 'failed';
    Usb4TunnelInactive: Result := 'down';
  else
    Result := 'unknown';
  end;
end;

function Usb4UidText(Uid: QWord): string;
begin
  Result := LowerCase(IntToHex(Uid, 16));
end;

function ParseUsb4Uid(const Text: string; out Uid: QWord): Boolean;
var
  Digits: string;
  Index: Integer;
  Digit: Integer;
begin
  Uid := 0;
  Digits := Trim(Text);
  if (Length(Digits) > 2) and (Digits[1] = '0') and ((Digits[2] = 'x') or (Digits[2] = 'X')) then
    Delete(Digits, 1, 2);
  if (Digits = '') or (Length(Digits) > 16) then
    Exit(False);
  for Index := 1 to Length(Digits) do
  begin
    case Digits[Index] of
      '0'..'9': Digit := Ord(Digits[Index]) - Ord('0');
      'a'..'f': Digit := Ord(Digits[Index]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Digits[Index]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    Uid := (Uid shl 4) or QWord(Digit);
  end;
  Result := True;
end;

function Usb4RouteText(Route: QWord): string;
begin
  Result := LowerCase(IntToHex(Route and QWord($7FFFFFFFFFFFFFFF), 1));
end;

function NameOf(const Field: array of Char): string;
begin
  Result := Trim(string(PChar(@Field[0])));
end;

function Usb4RouterName(constref Router: TAbiUsb4Router): string;
begin
  Result := Trim(NameOf(Router.VendorName) + ' ' + NameOf(Router.DeviceName));
  if Result = '' then
    Result := Format('%.4x:%.4x', [Router.VendorId, Router.DeviceId]);
end;

function Usb4LinkText(constref Router: TAbiUsb4Router): string;
begin
  if Router.Depth = 0 then
    Exit('-');
  if Router.LinkLanes = 0 then
    Exit('not known');
  Result := Format('Gen %d x%d (%d Gb/s)', [Router.LinkGeneration, Router.LinkLanes,
    Router.LinkGigabitsPerLane * Router.LinkLanes]);
end;

function Usb4VersionText(constref Router: TAbiUsb4Router): string;
begin
  if Router.Usb4Version = 0 then
    Result := 'Thunderbolt 3'
  else
    Result := 'USB4 v' + IntToStr(Router.Usb4Version);
end;

end.
