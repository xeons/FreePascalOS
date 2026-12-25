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

{ The A2DP source's pacing (Bluetooth.MediaPacing) against PipeWire's
  media sink: packets dropped past four waiting, the bitpool down by 2
  at most every half second and up by 1 at most every second when
  nothing waits, within max(sink minimum, 12) and the negotiated one;
  the ring read only as far as the mixer wrote it. And connecting to a
  device that has a link, or is making one (Bluetooth.ConnectRules),
  as Linux's hci_connect_acl. }
unit BluetoothTest.Pacing;

{$mode objfpc}
{$H+}

interface

procedure TestMediaPacing;
procedure TestConnectRules;

implementation

uses
  SysUtils,
  TestChecks,
  Bluetooth.MediaPacing,
  Bluetooth.ConnectRules;

procedure TestMediaPacing;
var
  Pacing: TMediaPacing;
  Changed: Boolean;
  Now: QWord;
  Index: Integer;
begin
  StartMediaPacing(Pacing, 2, 53, 1000);
  Check((Pacing.Bitpool = 53) and (Pacing.MinimumBitpool = 12), 'pacing starts at the negotiated bitpool, floor 12');
  Check(MediaPacketGoes(Pacing, 0, 1010, Changed) and not Changed, 'a packet with nothing waiting goes');
  Check(MediaPacketGoes(Pacing, 3, 1020, Changed), 'three waiting: it still goes');
  Check(not MediaPacketGoes(Pacing, 4, 1030, Changed) and not Changed,
    'four waiting: dropped, the bitpool kept (a check was under half a second ago)');
  Check(not MediaPacketGoes(Pacing, 4, 1600, Changed) and Changed and (Pacing.Bitpool = 51),
    'dropped half a second on: the bitpool down by 2');
  Check(not MediaPacketGoes(Pacing, 5, 1800, Changed) and not Changed and (Pacing.Bitpool = 51),
    'and not again within half a second');
  Check(MediaPacketGoes(Pacing, 1, 2700, Changed) and not Changed and (Pacing.Bitpool = 51),
    'a second on with a packet waiting: not raised');
  Check(MediaPacketGoes(Pacing, 0, 3800, Changed) and Changed and (Pacing.Bitpool = 52),
    'a second on with nothing waiting: raised by 1');
  Check(MediaPacketGoes(Pacing, 0, 4300, Changed) and not Changed, 'not again within the second');
  Now := 5000;
  for Index := 1 to 40 do
  begin
    MediaPacketGoes(Pacing, 9, Now, Changed);
    Inc(Now, 600);
  end;
  Check(Pacing.Bitpool = 12, Format('a congested link brings it down to 12, no further (%d)', [Pacing.Bitpool]));
  for Index := 1 to 60 do
  begin
    MediaPacketGoes(Pacing, 0, Now, Changed);
    Inc(Now, 1100);
  end;
  Check(Pacing.Bitpool = 53, Format('a clear link brings it back up to the negotiated one (%d)', [Pacing.Bitpool]));
  Check(Pacing.Dropped = 43, Format('the dropped packets are counted (%d)', [Pacing.Dropped]));
  StartMediaPacing(Pacing, 30, 40, 0);
  Check(Pacing.MinimumBitpool = 30, 'a sink''s minimum above 12 is kept');
  StartMediaPacing(Pacing, 2, 10, 0);
  Check((Pacing.MinimumBitpool = 10) and (Pacing.Bitpool = 10), 'a negotiated bitpool under 12 stays');
  Check(ReadableFrames(0, 2000, 4096) = 2000, 'reading follows the clock while the mixer is ahead');
  Check(ReadableFrames(4000, 9000, 6144) = 6144, 'not past what the mixer wrote');
  Check(ReadableFrames(7000, 9000, 6144) = 7000, 'never back');
end;

procedure TestConnectRules;
var
  Repetition: Byte;
  ClockOffset: Word;
begin
  Check(ChooseConnectStep(True, 0, 5000) = ConnectUseLink, 'a link that is up is used');
  Check(ChooseConnectStep(True, 4000, 5000) = ConnectUseLink, 'even while another comes in');
  Check(ChooseConnectStep(False, 4000, 5000) = ConnectWaitForLink, 'a link being made to us is waited for');
  Check(ChooseConnectStep(False, 4000, 4000 + IncomingLinkMilliseconds) = ConnectPage,
    'one that never completed is not waited for');
  Check(ChooseConnectStep(False, 0, 5000) = ConnectPage, 'otherwise the device is paged');
  Check(ChooseAlreadyExistsStep(True) = AlreadyUseLink, '0Bh with a link up: it is used');
  Check(ChooseAlreadyExistsStep(False) = AlreadyWaitForLink, '0Bh without: its Connection Complete is waited for');
  { hci_acl_create_conn_sync's page parameters. }
  ChoosePageParameters(1000, 1000 + InquiryEntryAgeMilliseconds, 1, $1234, Repetition, ClockOffset);
  Check((Repetition = 1) and (ClockOffset = $9234), 'a 60 s old inquiry result gives its mode and offset (valid bit set)');
  ChoosePageParameters(1000, 1001 + InquiryEntryAgeMilliseconds, 1, $1234, Repetition, ClockOffset);
  Check((Repetition = 2) and (ClockOffset = 0), 'an older one: R2, no offset');
  ChoosePageParameters(0, 5000, 0, 0, Repetition, ClockOffset);
  Check((Repetition = 2) and (ClockOffset = 0), 'no inquiry result (a paired device after boot): R2, no offset');
  Check(AclPacketTypes($FF) = $CC18, '3- and 5-slot controller: DM1 DH1 DM3 DH3 DM5 DH5');
  Check(AclPacketTypes($00) = $0018, 'a 1-slot controller: DM1 DH1');
  Check((AllowRoleSwitch($20) = 1) and (AllowRoleSwitch($DF) = 0), 'role switch allowed only with LMP_RSWITCH');
end;

end.
