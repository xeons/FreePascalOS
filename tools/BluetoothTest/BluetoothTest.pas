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
  make bluetooth-test: the Bluetooth stack's host-testable parts.

    BluetoothTest [LINUX_FIRMWARE [SBC_OUTPUT]]

  HCI packets, L2CAP reassembly and fragmenting, the USB transport's
  packet streams, the SMP functions against the Core specification's
  sample data (Vol 3 Part H Appendix D: c1, s1, f4, f5, f6, g2, ah), the
  Intel version answers and firmware names, Secure Send fragmenting (of
  a made-up file, and of linux-firmware's ibt files when they are in
  LINUX_FIRMWARE), the standard initialization's plan and the setup and
  open against a made-up controller (stubs/ stands in for the kernel
  units the controller needs), L2CAP signalling, SDP data elements, AVDTP and the
  SBC encoder (round trip through a small decoder), the A2DP source's
  pacing and the rules for connecting to a device that has a link. With SBC_OUTPUT the
  encoded stream is written there for scripts/check-sbc.sh.
}
program BluetoothTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  TestChecks,
  BluetoothTest.Core,
  BluetoothTest.Intel,
  BluetoothTest.IntelRules,
  BluetoothTest.Qualcomm,
  BluetoothTest.Broadcom,
  BluetoothTest.InitPlan,
  BluetoothTest.Open,
  BluetoothTest.Sco,
  BluetoothTest.Sbc,
  BluetoothTest.Protocols,
  BluetoothTest.Pacing,
  BluetoothTest.Channels,
  BluetoothTest.Profiles;

var
  FirmwareDirectory: string = '';
  SbcOutput: string = '';

begin
  if ParamCount >= 1 then
    FirmwareDirectory := ParamStr(1);
  if ParamCount >= 2 then
    SbcOutput := ParamStr(2);
  TestHciPackets;
  TestAclReassembly;
  TestUsbStreams;
  TestSmpCrypto;
  TestIntelVersions;
  TestIntelSecureSend(FirmwareDirectory);
  TestIntelRules(FirmwareDirectory);
  TestQualcommSetup(FirmwareDirectory);
  TestBroadcomSetup(FirmwareDirectory);
  TestInitPlan;
  TestControllerOpen;
  TestVoiceLinks;
  TestSbc(SbcOutput);
  TestProtocols;
  TestMediaPacing;
  TestConnectRules;
  TestLeCredits;
  TestFrameQueue;
  TestServiceProfiles;
  FinishChecks('Bluetooth');
end.
