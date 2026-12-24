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
  The driver service's port "usbaccess": a program asks for an
  interface of a USB device no driver has (Sys.UsbAccess.AskUsbAccess),
  and the service authorizes the program's process for it in the
  kernel (ControlUsbRawAuthorize) when the rules in
  /etc/drivers/usb-access let one of the user's groups have the device
  (Driver.UsbAccessRules). Each answer goes to the Security log. Runs on
  a thread of its own beside the service's channel to the kernel.
}
unit DriverService.UsbAccess;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes;

type
  TUsbAccessService = class(TThread)
  protected
    procedure Execute; override;
  end;

{ Starts serving the port (False if it could not be made). }
function StartUsbAccessService: Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Kernel,
  Sys.Logging,
  Sys.LogRecords,
  Sys.UsbAccess,
  Util.Accounts,
  Driver.UsbAccessRules;

const
  AcceptMilliseconds = 1000;
  LogSource = 'driverservice';
  EventAuthorized = 40;
  EventRefused = 41;

var
  Port: Int64 = -1;

function FindTarget(const Location: string; InterfaceNumber: Byte; out Target: TUsbAccessTarget): LongInt;
var
  Devices: TUsbDeviceArray;
  Error: LongInt;
  Index: Integer;
  Item: Integer;
begin
  Target := Default(TUsbAccessTarget);
  Devices := ListUsbDevices(Error);
  if Error <> ErrorNone then
    Exit(Error);
  for Index := 0 to High(Devices) do
    if Devices[Index].Location = Location then
      for Item := 0 to High(Devices[Index].Interfaces) do
        if Devices[Index].Interfaces[Item].Number = InterfaceNumber then
        begin
          Target.Vendor := Devices[Index].Vendor;
          Target.Product := Devices[Index].Product;
          Target.InterfaceClass := Devices[Index].Interfaces[Item].InterfaceClass;
          Exit(ErrorNone);
        end;
  Result := ErrorNotFound;
end;

function GroupNamesOf(UserId: LongWord): TStringArray;
var
  Ids: TIdArray;
  Index: Integer;
begin
  Result := nil;
  Ids := GroupsOfUser(UserId);
  SetLength(Result, Length(Ids));
  for Index := 0 to High(Ids) do
    Result[Index] := GroupNameOrNumber(Ids[Index]);
end;

function Decide(const Peer: TAbiChannelPeer; const Request: TUsbAccessRequest): LongInt;
var
  Location: string;
  Target: TUsbAccessTarget;
  Rules: TStringList;
  Rule: string;
  Allowed: Boolean;
  What: string;
begin
  Location := StrPas(PChar(@Request.Location[0]));
  if Length(Location) >= SizeOf(Request.Location) then
    Exit(ErrorInvalidArgument);
  Result := FindTarget(Location, Byte(Request.InterfaceNumber), Target);
  if Result <> ErrorNone then
    Exit;
  What := Format('%s interface %d (%s:%s)', [Location, Request.InterfaceNumber,
    LowerCase(IntToHex(Target.Vendor, 4)), LowerCase(IntToHex(Target.Product, 4))]);
  Allowed := Peer.UserId = 0;
  Rule := 'root';
  if not Allowed then
  begin
    Rules := TStringList.Create;
    try
      if FileExists(UsbAccessRulesFile) then
        Rules.LoadFromFile(UsbAccessRulesFile);
      Allowed := UsbAccessAllowed(Rules, Target, GroupNamesOf(Peer.UserId), Rule);
    finally
      Rules.Free;
    end;
  end;
  if not Allowed then
  begin
    LogToChannel(ChannelSecurity, LogSource, SeverityNotice, EventRefused,
      'raw USB access refused: ' + What + ' for ' + UserNameOrNumber(Peer.UserId),
      ['process', IntToStr(Peer.ProcessId)]);
    Exit(ErrorAccessDenied);
  end;
  Result := AuthorizeUsbInterface(Location, Byte(Request.InterfaceNumber), Peer.ProcessId);
  if Result = ErrorNone then
    LogToChannel(ChannelSecurity, LogSource, SeverityInfo, EventAuthorized,
      'raw USB access: ' + What + ' for ' + UserNameOrNumber(Peer.UserId) + ' (' + Rule + ')',
      ['process', IntToStr(Peer.ProcessId)]);
end;

procedure Serve(Channel: Int64);
var
  Request: TUsbAccessRequest;
  Reply: TUsbAccessReply;
  Peer: TAbiChannelPeer;
  Length: QWord;
  Handles: array[0..MaximumMessageHandles - 1] of Int64;
  HandleCount: QWord;
  Index: Integer;
begin
  Request := Default(TUsbAccessRequest);
  if WaitForMessage(Channel, @Request, SizeOf(Request), Length, Handles, HandleCount, UsbAccessAskTimeout) <>
     ErrorNone then
    Exit;
  for Index := 0 to Integer(HandleCount) - 1 do
    if Handles[Index] >= 0 then
      CloseHandle(Handles[Index]);
  Reply := Default(TUsbAccessReply);
  Reply.Size := SizeOf(Reply);
  if (Length < SizeOf(Request)) or (GetChannelPeer(Channel, Peer) <> ErrorNone) then
    Reply.Status := ErrorInvalidArgument
  else
    Reply.Status := Decide(Peer, Request);
  SendMessage(Channel, @Reply, SizeOf(Reply), []);
end;

procedure TUsbAccessService.Execute;
var
  Channel: Int64;
  Waited: array[0..0] of Int64;
begin
  while not Terminated do
  begin
    Waited[0] := Port;
    KernelWaitForHandles(@Waited[0], 1, AcceptMilliseconds, 0);
    Channel := AcceptConnection(Port);
    if Channel < 0 then
      Continue;
    Serve(Channel);
    CloseHandle(Channel);
  end;
end;

function StartUsbAccessService: Boolean;
begin
  Port := CreatePort(UsbAccessPortName);
  Result := Port >= 0;
  if Result then
    TUsbAccessService.Create(False);
end;

end.
