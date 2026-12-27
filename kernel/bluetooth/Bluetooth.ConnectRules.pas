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

  The page itself takes the page scan repetition mode and clock offset
  from the inquiry result when it is at most 60 s old
  (INQUIRY_ENTRY_AGE_MAX), the offset with its valid bit (8000h);
  otherwise R2 and no offset, as hci_acl_create_conn_sync does. The
  packet types are hdev->pkt_type's ACL ones (DM1 and DH1, DM3 and DH3
  with LMP_3SLOT, DM5 and DH5 with LMP_5SLOT, the EDR types allowed);
  a role switch is allowed when the controller can do one
  (lmp_rswitch_capable; we never ask to stay central).

  Plain Pascal: tools/BluetoothTest checks it.
}
unit Bluetooth.ConnectRules;

{$mode objfpc}

interface

const
  HciAclConnectionExists = $0B;
  { How long an accepted incoming link may take to complete. }
  IncomingLinkMilliseconds = 10000;
  { INQUIRY_ENTRY_AGE_MAX. }
  InquiryEntryAgeMilliseconds = 60000;
  { The page scan repetition mode without an inquiry result. }
  DefaultPageScanRepetition = $02;
  ClockOffsetValid = $8000;
  { HCI_DM1 ... HCI_DH5 (hci.h). }
  PacketDm1 = $0008;
  PacketDh1 = $0010;
  PacketDm3 = $0400;
  PacketDh3 = $0800;
  PacketDm5 = $4000;
  PacketDh5 = $8000;
  { LMP_3SLOT, LMP_5SLOT, LMP_RSWITCH: byte 0 of the LMP features. }
  FeatureThreeSlot = $01;
  FeatureFiveSlot = $02;
  FeatureRoleSwitch = $20;

type
  TConnectStep = (ConnectUseLink, ConnectWaitForLink, ConnectPage);
  TAlreadyExistsStep = (AlreadyUseLink, AlreadyWaitForLink);

{ HasLink: a link to the address is up; IncomingAt: when we accepted its
  Connection Request (0 if we did not, or it completed). }
function ChooseConnectStep(HasLink: Boolean; IncomingAt, Now: QWord): TConnectStep;
function ChooseAlreadyExistsStep(HasLink: Boolean): TAlreadyExistsStep;
{ InquiryAt: when the device's inquiry result came (0: none);
  Repetition and ClockOffset: that result's (the offset as the event
  gave it). }
procedure ChoosePageParameters(InquiryAt, Now: QWord; Repetition: Byte; ClockOffset: Word;
  out PageRepetition: Byte; out PageClockOffset: Word);
{ From byte 0 of the controller's LMP features. }
function AclPacketTypes(LocalFeatures0: Byte): Word;
function AllowRoleSwitch(LocalFeatures0: Byte): Byte;

implementation

function AclPacketTypes(LocalFeatures0: Byte): Word;
begin
  Result := PacketDm1 or PacketDh1;
  if (LocalFeatures0 and FeatureThreeSlot) <> 0 then
    Result := Result or PacketDm3 or PacketDh3;
  if (LocalFeatures0 and FeatureFiveSlot) <> 0 then
    Result := Result or PacketDm5 or PacketDh5;
end;

function AllowRoleSwitch(LocalFeatures0: Byte): Byte;
begin
  if (LocalFeatures0 and FeatureRoleSwitch) <> 0 then
    Result := 1
  else
    Result := 0;
end;

function ChooseConnectStep(HasLink: Boolean; IncomingAt, Now: QWord): TConnectStep;
begin
  if HasLink then
    Result := ConnectUseLink
  else if (IncomingAt <> 0) and (Now >= IncomingAt) and (Now - IncomingAt < IncomingLinkMilliseconds) then
    Result := ConnectWaitForLink
  else
    Result := ConnectPage;
end;

procedure ChoosePageParameters(InquiryAt, Now: QWord; Repetition: Byte; ClockOffset: Word;
  out PageRepetition: Byte; out PageClockOffset: Word);
begin
  if (InquiryAt <> 0) and (Now >= InquiryAt) and (Now - InquiryAt <= InquiryEntryAgeMilliseconds) then
  begin
    PageRepetition := Repetition;
    PageClockOffset := ClockOffset or ClockOffsetValid;
  end
  else
  begin
    PageRepetition := DefaultPageScanRepetition;
    PageClockOffset := 0;
  end;
end;

function ChooseAlreadyExistsStep(HasLink: Boolean): TAlreadyExistsStep;
begin
  if HasLink then
    Result := AlreadyUseLink
  else
    Result := AlreadyWaitForLink;
end;

end.
