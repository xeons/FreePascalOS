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
  USB audio devices' quirks, as Linux 7.3.7's sound/usb/quirks.c keeps
  them: the flag table (quirk_flags_table[], generated into
  Drivers.UsbAudioQuirkTable.inc by scripts/make-usb-audio-quirk-table.py,
  looked up as snd_usb_init_quirk_flags_table does: the first entry of
  the device's vendor and product, or of its vendor alone, whose
  manufacturer and product strings match when it names them), the
  flags' bits (usbaudio.h's QUIRK_TYPE_*), the class request delays
  (snd_usb_ctl_msg_quirk), the alternate settings skipped
  (snd_usb_apply_interface_quirk with device_setup 0)
  and the endpoint attribute fixes (snd_usb_audioformat_attributes_quirk).

  Plain Pascal: the host test (tools/UsbAudioTest) runs it.
}
unit Drivers.UsbAudioQuirks;

{$mode objfpc}

interface

const
  { usbaudio.h's QUIRK_TYPE_* as bits. }
  UsbAudioQuirkGetSampleRate = QWord(1) shl 0;
  UsbAudioQuirkShareMediaDevice = QWord(1) shl 1;
  UsbAudioQuirkAlignTransfer = QWord(1) shl 2;
  UsbAudioQuirkTxLength = QWord(1) shl 3;
  UsbAudioQuirkPlaybackFirst = QWord(1) shl 4;
  UsbAudioQuirkSkipClockSelector = QWord(1) shl 5;
  UsbAudioQuirkIgnoreClockSource = QWord(1) shl 6;
  UsbAudioQuirkInterfaceDsdDac = QWord(1) shl 7;
  UsbAudioQuirkControlDelay = QWord(1) shl 8;
  UsbAudioQuirkControlDelay1Ms = QWord(1) shl 9;
  UsbAudioQuirkControlDelay5Ms = QWord(1) shl 10;
  UsbAudioQuirkInterfaceDelay = QWord(1) shl 11;
  UsbAudioQuirkValidateRates = QWord(1) shl 12;
  UsbAudioQuirkDisableAutosuspend = QWord(1) shl 13;
  UsbAudioQuirkIgnoreControlError = QWord(1) shl 14;
  UsbAudioQuirkDsdRaw = QWord(1) shl 15;
  UsbAudioQuirkSetInterfaceFirst = QWord(1) shl 16;
  UsbAudioQuirkGenericImplicitFeedback = QWord(1) shl 17;
  UsbAudioQuirkSkipImplicitFeedback = QWord(1) shl 18;
  UsbAudioQuirkInterfaceSkipClose = QWord(1) shl 19;
  UsbAudioQuirkForceInterfaceReset = QWord(1) shl 20;
  UsbAudioQuirkFixedRate = QWord(1) shl 21;
  UsbAudioQuirkMicrophoneResolution16 = QWord(1) shl 22;
  UsbAudioQuirkMicrophoneResolution384 = QWord(1) shl 23;
  UsbAudioQuirkMixerPlaybackMinimumMute = QWord(1) shl 24;
  UsbAudioQuirkMixerCaptureMinimumMute = QWord(1) shl 25;
  UsbAudioQuirkSkipInterfaceSetup = QWord(1) shl 26;
  UsbAudioQuirkMixerPlaybackLinearVolume = QWord(1) shl 27;
  UsbAudioQuirkMixerCaptureLinearVolume = QWord(1) shl 28;
  UsbAudioQuirkSilenceOnEmptyFeedback = QWord(1) shl 29;
  UsbAudioQuirkMixerGetCurrentOk = QWord(1) shl 30;
  UsbAudioQuirkPlaybackUrbFixup = QWord(1) shl 31;
  UsbAudioQuirkAlwaysSetRate = QWord(1) shl 32;

  { The class-specific endpoint attributes (UAC_EP_CS_ATTR_*). }
  UsbAudioAttributeSampleRate = $01;
  UsbAudioAttributePitchControl = $02;
  UsbAudioAttributeFillMaximum = $80;

  { Endpoint bmAttributes: the synchronization type. }
  UsbEndpointSyncMask = $0C;
  UsbEndpointSyncNone = $00;
  UsbEndpointSyncAsync = $04;
  UsbEndpointSyncAdaptive = $08;
  UsbEndpointSyncSync = $0C;
  UsbEndpointUsageMask = $30;
  UsbEndpointUsageData = $00;
  UsbEndpointUsageFeedback = $10;
  UsbEndpointUsageImplicitFeedback = $20;

type
  TUsbAudioQuirkEntry = record
    { Vendor in the high word, product in the low (0: every product). }
    Id: LongWord;
    Flags: QWord;
    HasManufacturer: Boolean;
    Manufacturer: PChar;
    HasProduct: Boolean;
    Product: PChar;
  end;

{ The vendor and product as Linux's USB_ID. }
function UsbAudioId(Vendor, Product: Word): LongWord;
{ The flags of the device (Manufacturer and Product its strings, nil
  when it has none), as snd_usb_init_quirk_flags_table. }
function UsbAudioQuirkFlags(Id: LongWord; Manufacturer, Product: PChar): QWord;
{ The entries of the table (quirk_flags_table's). }
function UsbAudioQuirkCount: Integer;
{ How long (milliseconds) to wait before a class request
  (snd_usb_ctl_msg_quirk: 20 ms, else 1 ms, else 5 ms; usleep_range's
  lower ends). }
function UsbAudioControlDelay(Flags: QWord): LongWord;
{ snd_usb_apply_interface_quirk for class devices: an alternate setting
  the driver leaves alone. }
function UsbAudioSkipsAlternate(Id: LongWord; InterfaceNumber, Alternate: Byte): Boolean;
{ snd_usb_audioformat_attributes_quirk: the format's endpoint
  attributes (UsbAudioAttribute*) and endpoint bmAttributes fixed. }
procedure UsbAudioFixAttributes(Id: LongWord; IsCapture: Boolean; var Attributes: Byte; var EndpointAttributes: Byte);

implementation

{$I Drivers.UsbAudioQuirkTable.inc}

function UsbAudioId(Vendor, Product: Word): LongWord;
begin
  Result := (LongWord(Vendor) shl 16) or Product;
end;

function SameText(Expected, Actual: PChar): Boolean;
begin
  if Actual = nil then
    Actual := '';
  while (Expected^ <> #0) and (Expected^ = Actual^) do
  begin
    Inc(Expected);
    Inc(Actual);
  end;
  Result := Expected^ = Actual^;
end;

function UsbAudioQuirkFlags(Id: LongWord; Manufacturer, Product: PChar): QWord;
var
  Index: Integer;
  Entry: ^TUsbAudioQuirkEntry;
begin
  Result := 0;
  for Index := 0 to UsbAudioQuirkEntryCount - 1 do
  begin
    Entry := @UsbAudioQuirkEntries[Index];
    if (Id <> Entry^.Id) and not (((Entry^.Id and $FFFF) = 0) and ((Entry^.Id shr 16) = (Id shr 16))) then
      Continue;
    if Entry^.HasManufacturer and not SameText(Entry^.Manufacturer, Manufacturer) then
      Continue;
    if Entry^.HasProduct and not SameText(Entry^.Product, Product) then
      Continue;
    Exit(Entry^.Flags);
  end;
end;

function UsbAudioQuirkCount: Integer;
begin
  Result := UsbAudioQuirkEntryCount;
end;

function UsbAudioControlDelay(Flags: QWord): LongWord;
begin
  if (Flags and UsbAudioQuirkControlDelay) <> 0 then
    Result := 20
  else if (Flags and UsbAudioQuirkControlDelay1Ms) <> 0 then
    Result := 1
  else if (Flags and UsbAudioQuirkControlDelay5Ms) <> 0 then
    Result := 5
  else
    Result := 0;
end;

function UsbAudioSkipsAlternate(Id: LongWord; InterfaceNumber, Alternate: Byte): Boolean;
begin
  { Presonus Studio 1810c: alternate setting 2 alone with device_setup 0
    (s1810c_skip_setting_quirk). The M-Audio Audiophile, Quattro and
    Fast Track Pro (UAC1) keep every setting with device_setup 0. }
  if Id = $194F010C then
    Result := Alternate <> 2
  else
    Result := False;
end;

procedure UsbAudioFixAttributes(Id: LongWord; IsCapture: Boolean; var Attributes: Byte; var EndpointAttributes: Byte);
begin
  case Id of
    { AudioTrak Optoplay: sets the rate attribute it does not have. }
    $0A920053:
      Attributes := Attributes and not UsbAudioAttributeSampleRate;
    { Creative SB Audigy 2 NX, M-Audio Audiophile USB: have it unset. }
    $041E3020, $07632003:
      Attributes := Attributes or UsbAudioAttributeSampleRate;
    { M-Audio Quattro and Fast Track Pro, a Plantronics headset, the
      Griffin iMic: adaptive IN marked although it is not. }
    $07632001, $07632012, $047F0CA1, $077D07AF:
      begin
        EndpointAttributes := EndpointAttributes and not UsbEndpointSyncMask;
        if IsCapture then
          EndpointAttributes := EndpointAttributes or UsbEndpointSyncSync
        else
          EndpointAttributes := EndpointAttributes or UsbEndpointSyncAdaptive;
      end;
    { MOTU MicroBook IIc: MaxPacketsOnly set by mistake. }
    $07FD0004:
      Attributes := Attributes and not UsbAudioAttributeFillMaximum;
    { Jieli USB PHY 2.0: the microphone wants full packets. }
    $12242A25:
      Attributes := Attributes or UsbAudioAttributeFillMaximum;
    { Opencomm2 UC dongle: the microphone wants no pitch control. }
    $35112B1E:
      if IsCapture then
        Attributes := Attributes and not UsbAudioAttributePitchControl;
  end;
end;

end.
