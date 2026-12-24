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
  What a request to connect to a BR/EDR device does when a link to it
  may already be there, as Linux's hci_connect_acl and
  hci_conn_complete_evt decide (net/bluetooth/hci_conn.c, hci_event.c,
  read for their behaviour):

  - a link to the address is up (whatever device record it was filed
    under): it is used, no paging;
  - the device is connecting to us (we accepted its Connection Request
    and its Connection Complete has not come): the request waits for
    that link instead of paging, which the controller would refuse with
    "ACL connection already exists" (0Bh);
  - otherwise the device is paged (Create Connection).

  And when the controller answers 0Bh all the same (a request of the
  device's crossed ours): with a link up it is used; without, the
  request waits for the link's Connection Complete (the attempt's time
  limit still holds) rather than fail.

  Plain Pascal: tools/BluetoothTest checks it.
}
unit Bluetooth.ConnectRules;

{$mode objfpc}

interface

const
  HciAclConnectionExists = $0B;
  { How long an accepted incoming link may take to complete. }
  IncomingLinkMilliseconds = 10000;

type
  TConnectStep = (ConnectUseLink, ConnectWaitForLink, ConnectPage);
  TAlreadyExistsStep = (AlreadyUseLink, AlreadyWaitForLink);

{ HasLink: a link to the address is up; IncomingAt: when we accepted its
  Connection Request (0 if we did not, or it completed). }
function ChooseConnectStep(HasLink: Boolean; IncomingAt, Now: QWord): TConnectStep;
function ChooseAlreadyExistsStep(HasLink: Boolean): TAlreadyExistsStep;

implementation

function ChooseConnectStep(HasLink: Boolean; IncomingAt, Now: QWord): TConnectStep;
begin
  if HasLink then
    Result := ConnectUseLink
  else if (IncomingAt <> 0) and (Now >= IncomingAt) and (Now - IncomingAt < IncomingLinkMilliseconds) then
    Result := ConnectWaitForLink
  else
    Result := ConnectPage;
end;

function ChooseAlreadyExistsStep(HasLink: Boolean): TAlreadyExistsStep;
begin
  if HasLink then
    Result := AlreadyUseLink
  else
    Result := AlreadyWaitForLink;
end;

end.
