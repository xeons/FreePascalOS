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
  What the USB4 connection managers show the rest of the system (the
  usb4 command, the Control Panel, CallReadHardwareData): each domain's
  record and the lists of its routers and tunnels, as ABI records.

  A connection manager publishes its whole domain after every change
  (records built without any I/O, copied in under a spin lock); readers
  copy out under the same lock, so nobody waits on a router.
}
unit Usb4.Report;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

const
  Usb4ReportDomains = 4;
  Usb4ReportRouters = 16;
  Usb4ReportTunnels = 24;

type
  TUsb4DomainReport = record
    Domain: TAbiUsb4Domain;
    RouterCount: Integer;
    Routers: array[0..Usb4ReportRouters - 1] of TAbiUsb4Router;
    TunnelCount: Integer;
    Tunnels: array[0..Usb4ReportTunnels - 1] of TAbiUsb4Tunnel;
  end;
  PUsb4DomainReport = ^TUsb4DomainReport;

procedure InitializeUsb4Report;
{ The number of domains shown (set once the host interfaces are found). }
procedure SetUsb4DomainCount(Count: Integer);
procedure PublishUsb4Domain(Index: Integer; constref Report: TUsb4DomainReport);
function DescribeUsb4Domain(Index: Integer; out Item: TAbiUsb4Domain): Boolean;
{ Index counts every domain's routers (tunnels), domain 0's first. }
function DescribeUsb4Router(Index: Integer; out Item: TAbiUsb4Router): Boolean;
function DescribeUsb4Tunnel(Index: Integer; out Item: TAbiUsb4Tunnel): Boolean;
{ Io.BuiltinDrivers: the readers above as the USB4 reports
  (Io.HardwareReports). }
procedure RegisterUsb4Reports;

procedure CopyReportText(var Target: array of Char; Text: PChar);

implementation

uses
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Io.HardwareReports;

var
  Lock: TSpinLock;
  DomainCount: Integer;
  Reports: array[0..Usb4ReportDomains - 1] of TUsb4DomainReport;

procedure InitializeUsb4Report;
begin
  InitializeSpinLock(Lock);
  DomainCount := 0;
  ZeroMemory(@Reports, SizeOf(Reports));
end;

procedure SetUsb4DomainCount(Count: Integer);
var
  Previous: TPriorityLevel;
begin
  if Count > Usb4ReportDomains then
    Count := Usb4ReportDomains;
  Previous := AcquireSpinLock(Lock);
  DomainCount := Count;
  ReleaseSpinLock(Lock, Previous);
end;

procedure PublishUsb4Domain(Index: Integer; constref Report: TUsb4DomainReport);
var
  Previous: TPriorityLevel;
begin
  if (Index < 0) or (Index >= Usb4ReportDomains) then
    Exit;
  Previous := AcquireSpinLock(Lock);
  Reports[Index] := Report;
  if Index >= DomainCount then
    DomainCount := Index + 1;
  ReleaseSpinLock(Lock, Previous);
end;

function DescribeUsb4Domain(Index: Integer; out Item: TAbiUsb4Domain): Boolean;
var
  Previous: TPriorityLevel;
begin
  ZeroMemory(@Item, SizeOf(Item));
  Previous := AcquireSpinLock(Lock);
  Result := (Index >= 0) and (Index < DomainCount);
  if Result then
    Item := Reports[Index].Domain;
  ReleaseSpinLock(Lock, Previous);
end;

function DescribeUsb4Router(Index: Integer; out Item: TAbiUsb4Router): Boolean;
var
  Previous: TPriorityLevel;
  Domain: Integer;
begin
  ZeroMemory(@Item, SizeOf(Item));
  Result := False;
  if Index < 0 then
    Exit;
  Previous := AcquireSpinLock(Lock);
  for Domain := 0 to DomainCount - 1 do
  begin
    if Index < Reports[Domain].RouterCount then
    begin
      Item := Reports[Domain].Routers[Index];
      Result := True;
      Break;
    end;
    Dec(Index, Reports[Domain].RouterCount);
  end;
  ReleaseSpinLock(Lock, Previous);
end;

function DescribeUsb4Tunnel(Index: Integer; out Item: TAbiUsb4Tunnel): Boolean;
var
  Previous: TPriorityLevel;
  Domain: Integer;
begin
  ZeroMemory(@Item, SizeOf(Item));
  Result := False;
  if Index < 0 then
    Exit;
  Previous := AcquireSpinLock(Lock);
  for Domain := 0 to DomainCount - 1 do
  begin
    if Index < Reports[Domain].TunnelCount then
    begin
      Item := Reports[Domain].Tunnels[Index];
      Result := True;
      Break;
    end;
    Dec(Index, Reports[Domain].TunnelCount);
  end;
  ReleaseSpinLock(Lock, Previous);
end;

procedure CopyReportText(var Target: array of Char; Text: PChar);
var
  Index: Integer;
begin
  Index := 0;
  if Text <> nil then
    while (Index < High(Target)) and (Text[Index] <> #0) do
    begin
      Target[Index] := Text[Index];
      Inc(Index);
    end;
  while Index <= High(Target) do
  begin
    Target[Index] := #0;
    Inc(Index);
  end;
end;

procedure RegisterUsb4Reports;
var
  Operations: TUsb4ReportOperations;
begin
  Operations.DescribeDomain := @DescribeUsb4Domain;
  Operations.DescribeRouter := @DescribeUsb4Router;
  Operations.DescribeTunnel := @DescribeUsb4Tunnel;
  Io.HardwareReports.RegisterUsb4Reports(Operations);
end;

end.
