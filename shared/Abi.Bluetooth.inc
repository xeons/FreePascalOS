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
  Bluetooth (/dev/bluetooth; kernel/bluetooth). Included at the end of
  Abi.SystemCalls.inc.

  /dev/bluetooth is root's alone (rw-------) and one open at a time:
  the Bluetooth service (/bin/bluetoothservice) holds it, and everyone
  else asks the service (Sys.BluetoothService). It drives the first
  Bluetooth controller.

  Reads return whole TAbiBluetoothEvent records and never wait (none
  ready: ErrorWouldBlock); the handle is ready while events wait.

  Requests (CallControlHandleWithData with the record named, or
  CallControlHandle with a number):

  - ControlBluetoothGetState: TAbiBluetoothState.
  - ControlBluetoothSetPower (number): 1 on, 0 off.
  - ControlBluetoothScan (number): seconds of inquiry and LE scanning
    (0 stops a scan).
  - ControlBluetoothSetDiscoverable (number): 1 lets other devices find
    and pair with this one (until 0, or the power goes off).
  - ControlBluetoothListDevices: TAbiBluetoothDeviceList, every device
    known (found by a scan, paired or connected).
  - ControlBluetoothPair, ...Connect, ...Disconnect, ...Remove:
    TAbiBluetoothAddressRequest. Pairing connects, authenticates and
    bonds; connecting brings up the device's profiles (HID, audio);
    removing disconnects and forgets its keys.
  - ControlBluetoothAnswer: TAbiBluetoothAnswer, the user's answer to
    a confirmation, passkey or PIN event.
  - ControlBluetoothLoadKey: TAbiBluetoothKey, a stored bond (the
    service gives every stored one after it opens the device).
}

const
  ControlBluetoothGetState = 700;
  ControlBluetoothSetPower = 701;
  ControlBluetoothScan = 702;
  ControlBluetoothSetDiscoverable = 703;
  ControlBluetoothListDevices = 704;
  ControlBluetoothPair = 705;
  ControlBluetoothConnect = 706;
  ControlBluetoothDisconnect = 707;
  ControlBluetoothRemove = 708;
  ControlBluetoothAnswer = 709;
  ControlBluetoothLoadKey = 710;

  BluetoothNameLength = 64;
  BluetoothMaximumDevices = 48;

  { Address types. }
  BluetoothAddressBrEdr = 0;
  BluetoothAddressLePublic = 1;
  BluetoothAddressLeRandom = 2;

  { TAbiBluetoothState.Setup: where bringing the controller up is.
    Firmware covers the whole setup (the vendor's firmware and the
    standard initialization; Message says which part is being done). }
  BluetoothSetupNone = 0;
  BluetoothSetupFirmware = 1;
  BluetoothSetupReady = 2;
  BluetoothSetupFailed = 3;

  { TAbiBluetoothDevice.Flags. }
  BluetoothDevicePaired = $0001;
  BluetoothDeviceConnected = $0002;
  { Seen by the latest scan. }
  BluetoothDeviceFound = $0004;
  BluetoothDeviceEncrypted = $0008;
  { Profiles running on the connection. }
  BluetoothDeviceHidActive = $0010;
  BluetoothDeviceAudioActive = $0020;
  { What the device is (class of device, appearance or services). }
  BluetoothDeviceIsHid = $0100;
  BluetoothDeviceIsAudio = $0200;
  BluetoothDeviceIsLowEnergy = $0400;
  BluetoothDeviceIsBrEdr = $0800;

  { TAbiBluetoothEvent.Kind. }
  BluetoothEventState = 1;
  BluetoothEventDeviceFound = 2;
  BluetoothEventScanFinished = 3;
  { Numeric comparison: Value is the six digits both sides show;
    Flags BluetoothEventJustWorks when there is no number (just works,
    the device asked). Answer yes or no. }
  BluetoothEventConfirm = 4;
  { Value is the passkey to type on the device (a keyboard), then
    Enter. Nothing to answer (No cancels). }
  BluetoothEventPasskeyDisplay = 5;
  { The device shows a passkey to type here: answer with Value. }
  BluetoothEventPasskeyRequest = 6;
  { A legacy device asks for a PIN: answer with Text. }
  BluetoothEventPinRequest = 7;
  { Pairing ended: Status 0 or the HCI/SMP failure code, Text why. }
  BluetoothEventPairingDone = 8;
  { A bond to store: Key. }
  BluetoothEventKeyCreated = 9;
  BluetoothEventConnected = 10;
  BluetoothEventDisconnected = 11;
  { The device's profile came up or went (Flags: what runs). }
  BluetoothEventProfiles = 12;

  BluetoothEventJustWorks = $0001;

  { TAbiBluetoothKey.Kinds. }
  BluetoothKeyLink = $0001;
  BluetoothKeyLongTerm = $0002;
  BluetoothKeyIdentity = $0004;

type
  TAbiBluetoothAddress = array[0..5] of Byte;

  TAbiBluetoothState = record
    { 1 if there is a controller. }
    Present: LongWord;
    Powered: LongWord;
    Scanning: LongWord;
    Discoverable: LongWord;
    Setup: LongWord;
    Address: TAbiBluetoothAddress;
    Reserved: Word;
    { HCI and LMP versions, the manufacturer (company id) and LMP
      subversion. }
    HciVersion: LongWord;
    Manufacturer: LongWord;
    LmpSubversion: LongWord;
    Name: array[0..BluetoothNameLength - 1] of Char;
    { The adapter ("Intel AX210 (8087:0032)") and its firmware file. }
    Adapter: array[0..63] of Char;
    Firmware: array[0..63] of Char;
    { Why the setup failed, or empty. }
    Message: array[0..95] of Char;
  end;
  PAbiBluetoothState = ^TAbiBluetoothState;

  TAbiBluetoothDevice = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    Flags: LongWord;
    ClassOfDevice: LongWord;
    Appearance: Word;
    Reserved2: Word;
    { dBm of the last advertisement or inquiry answer; 0 unknown. }
    Rssi: LongInt;
    Name: array[0..BluetoothNameLength - 1] of Char;
  end;
  PAbiBluetoothDevice = ^TAbiBluetoothDevice;

  TAbiBluetoothDeviceList = record
    Count: LongWord;
    Reserved: LongWord;
    Devices: array[0..BluetoothMaximumDevices - 1] of TAbiBluetoothDevice;
  end;
  PAbiBluetoothDeviceList = ^TAbiBluetoothDeviceList;

  TAbiBluetoothAddressRequest = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
  end;
  PAbiBluetoothAddressRequest = ^TAbiBluetoothAddressRequest;

  TAbiBluetoothAnswer = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    { 1 yes (or the passkey/PIN given), 0 no. }
    Accept: Byte;
    Value: LongWord;
    Text: array[0..15] of Char;
  end;
  PAbiBluetoothAnswer = ^TAbiBluetoothAnswer;

  { A bond: BR/EDR link key, LE long term key (with its EDIV and Rand
    for legacy pairing) and identity resolving key. }
  TAbiBluetoothKey = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    LinkKeyType: Byte;
    Kinds: LongWord;
    LinkKey: array[0..15] of Byte;
    LongTermKey: array[0..15] of Byte;
    Rand: QWord;
    Ediv: Word;
    KeySize: Byte;
    { Bit 0 authenticated (MITM), bit 1 LE Secure Connections. }
    LongTermFlags: Byte;
    Reserved: LongWord;
    IdentityKey: array[0..15] of Byte;
    { What the device is, so it can be listed and reconnected. }
    ClassOfDevice: LongWord;
    Appearance: Word;
    Reserved2: Word;
    Name: array[0..BluetoothNameLength - 1] of Char;
  end;
  PAbiBluetoothKey = ^TAbiBluetoothKey;

  TAbiBluetoothEvent = record
    Kind: LongWord;
    Flags: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    Status: LongWord;
    Value: LongWord;
    Text: array[0..BluetoothNameLength - 1] of Char;
    Key: TAbiBluetoothKey;
  end;
  PAbiBluetoothEvent = ^TAbiBluetoothEvent;
