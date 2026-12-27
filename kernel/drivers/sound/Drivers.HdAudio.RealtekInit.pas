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
  The start-up a Realtek codec gets from Linux before its paths are set
  (sound/hda/codecs/realtek: alc_fill_eapd_coef, alc225_init with
  alc285_hp_init, alc_auto_setup_eapd; read for their behaviour, the
  values are the codecs'):

  - the external amplifier (EAPD) lines are handed to the EAPD verb
    (alc_fill_eapd_coef: per codec, a processing coefficient bit; on
    the Framework 16's ALC295, coefficient 67h's top nibble set to 3,
    36h's bit 13 and 10h's bit 9 cleared). Left as the BIOS had them
    the amplifier may follow a hardware line instead of the driver;
  - on the ALC225 family (ALC215, ALC225, ALC285, ALC289, ALC295,
    ALC299; not the ALC245 or ALC287 variants) the headphone
    amplifier's depop calibration (alc285_hp_init), at start and after
    a resume, as Linux runs it at boot and resume, then a plugged
    headphone's pin powered up in Linux's order (alc225_init);
  - EAPD on for the pins Linux turns it on for (0Fh, 10h, 14h, 15h,
    17h) that have the line, whether a path uses them or not.

  Plain Pascal (tools/HdAudioTest), sleeping through a Delay routine.
}
unit Drivers.HdAudio.RealtekInit;

{$mode objfpc}

interface

uses
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.HeadsetMode;

const
  PinHasExternalAmplifier = $10000;
  RealtekDepopNode = $58;

{ DeviceId: the codec's (vendor 10ECh); HeadphonePin: the board's
  headphone pin, 0 if it has none. }
procedure StartRealtekCodec(constref Access: THdAudioCodecAccess; DeviceId: Word; HeadphonePin: LongWord;
  Delay: TDelayRoutine);
{ alc_fill_eapd_coef alone. }
procedure HandEapdToVerb(constref Access: THdAudioCodecAccess; DeviceId: Word);
{ The codecs that get alc285_hp_init (Coefficient0: coefficient 0,
  which tells an ALC245 from an ALC215/285/289). }
function NeedsHeadphoneDepop(DeviceId: Word; Coefficient0: LongWord): Boolean;

implementation

const
  ExtraCoefficientNode = $57;
  EapdPins: array[0..4] of Byte = ($0F, $10, $14, $15, $17);
  SecondHeadphonePin = $16;
  CoefficientUnreadable = $FFFFFFFF;
  AmplifierOutMute = $B080;
  AmplifierOutUnmute = $B000;

procedure Pause(Delay: TDelayRoutine; Milliseconds: LongWord);
begin
  if Assigned(Delay) then
    Delay(Milliseconds);
end;

procedure Update(constref Access: THdAudioCodecAccess; Index, Mask, Bits: LongWord);
begin
  UpdateCoefficient(Access, RealtekCoefficientNode, Index, Mask, Bits);
end;

procedure HandEapdToVerb(constref Access: THdAudioCodecAccess; DeviceId: Word);
var
  Coefficient0: LongWord;
begin
  Coefficient0 := ReadCoefficient(Access, RealtekCoefficientNode, 0);
  case DeviceId of
    $0262: Update(Access, $7, 0, 1 shl 5);
    $0267, $0268: Update(Access, $7, 0, 1 shl 13);
    $0269:
      case Coefficient0 and $F0 of
        $10: Update(Access, $D, 0, 1 shl 14);
        $20: Update(Access, $4, 1 shl 15, 0);
        $30: Update(Access, $10, 1 shl 9, 0);
      end;
    $0280, $0284, $0290, $0292: Update(Access, $4, 1 shl 15, 0);
    $0225, $0295, $0299:
      begin
        Update(Access, $67, $F000, $3000);
        Update(Access, $36, 1 shl 13, 0);
        Update(Access, $10, 1 shl 9, 0);
      end;
    $0215, $0236, $0245, $0256, $0257, $0285, $0289:
      begin
        Update(Access, $36, 1 shl 13, 0);
        Update(Access, $10, 1 shl 9, 0);
      end;
    $0230, $0233, $0235, $0255, $0282, $0283, $0286, $0288, $0298, $0300:
      Update(Access, $10, 1 shl 9, 0);
    $0275: Update(Access, $E, 0, 1 shl 0);
    $0287:
      begin
        Update(Access, $10, 1 shl 9, 0);
        WriteCoefficient(Access, RealtekCoefficientNode, $8, $4AB7);
      end;
    $0293: Update(Access, $A, 1 shl 13, 0);
    $0234, $0274:
      begin
        WriteCoefficient(Access, RealtekCoefficientNode, $6E, $0C25);
        Update(Access, $10, 1 shl 15, 0);
      end;
    $0294, $0700, $0701, $0703, $0711: Update(Access, $10, 1 shl 15, 0);
    $0662: if (Coefficient0 and $F0) = $30 then Update(Access, $4, 1 shl 10, 0);
    $0272, $0273, $0663, $0665, $0670, $0671, $0672: Update(Access, $D, 0, 1 shl 14);
    $0222, $0623: Update(Access, $19, 1 shl 13, 0);
    $0668: Update(Access, $7, 3 shl 13, 0);
    $0867: Update(Access, $4, 1 shl 10, 0);
    $0888: if ((Coefficient0 and $F0) = $20) or ((Coefficient0 and $F0) = $30) then Update(Access, $7, 1 shl 5, 0);
    $0892, $0897: Update(Access, $7, 1 shl 5, 0);
    $0899, $0900, $0B00, $1168, $1220: Update(Access, $7, 1 shl 1, 0);
  end;
end;

function NeedsHeadphoneDepop(DeviceId: Word; Coefficient0: LongWord): Boolean;
begin
  case DeviceId of
    $0225, $0295, $0299: Result := True;
    { ALC215 unless coefficient 0 says ALC245. }
    $0215, $0285, $0289: Result := (Coefficient0 and $10) = 0;
  else
    Result := False;
  end;
end;

{ alc285_hp_init: the headphone amplifier's depop procedure. }
procedure CalibrateHeadphoneDepop(constref Access: THdAudioCodecAccess; HeadphonePin: LongWord;
  Delay: TDelayRoutine);
var
  AmplifierControl, DigitalMisc, Passthrough, Value: LongWord;
  Polls: Integer;
begin
  WriteCoefficient(Access, RealtekDepopNode, $00, $1888);
  Update(Access, $4A, 1 shl 15, 1 shl 15);
  AmplifierControl := ReadCoefficient(Access, RealtekCoefficientNode, $38);
  DigitalMisc := ReadCoefficient(Access, RealtekCoefficientNode, $0D);
  Passthrough := ReadCoefficient(Access, RealtekCoefficientNode, $36);
  Update(Access, $38, 1 shl 4, 0);
  Update(Access, $0D, $110, 0);
  Update(Access, $67, $F000, $3000);
  if HeadphonePin <> 0 then
    CodecShortVerb(Access, HeadphonePin, VerbSetAmplifier, AmplifierOutMute);
  Pause(Delay, 130);
  Update(Access, $36, 1 shl 14, 1 shl 14);
  Update(Access, $36, 1 shl 13, 0);
  if HeadphonePin <> 0 then
    CodecVerb(Access, HeadphonePin, VerbSetPinControl, 0);
  Pause(Delay, 10);
  { Depop by hand. }
  WriteCoefficient(Access, RealtekCoefficientNode, $67, 0);
  WriteCoefficient(Access, RealtekDepopNode, $00, $7880);
  WriteCoefficient(Access, RealtekDepopNode, $0F, $F049);
  UpdateCoefficient(Access, RealtekDepopNode, $03, $00F0, $00C0);
  { Start it and wait (a second at most) for it to finish. }
  WriteCoefficient(Access, RealtekDepopNode, $00, $F888);
  Value := ReadCoefficient(Access, RealtekDepopNode, $00);
  Polls := 0;
  while (Polls < 20) and (Value <> CoefficientUnreadable) and ((Value and $8000) <> 0) do
  begin
    Pause(Delay, 50);
    Value := ReadCoefficient(Access, RealtekDepopNode, $00);
    Inc(Polls);
  end;
  if Value <> CoefficientUnreadable then
    WriteCoefficient(Access, RealtekDepopNode, $00, Value);
  if AmplifierControl <> CoefficientUnreadable then
    Update(Access, $38, 1 shl 4, AmplifierControl and (1 shl 4));
  if DigitalMisc <> CoefficientUnreadable then
    Update(Access, $0D, $110, DigitalMisc and $110);
  if Passthrough <> CoefficientUnreadable then
    Update(Access, $36, 3 shl 13, Passthrough and (3 shl 13));
  Pause(Delay, 50);
  Update(Access, $4A, 1 shl 15, 0);
end;

function HeadphonePlugged(constref Access: THdAudioCodecAccess; Pin: LongWord): Boolean;
begin
  Result := (WidgetType(Access, Pin) = WidgetTypePin) and
    ((PinCapabilities(Access, Pin) and PinCanDetectPresence) <> 0) and
    ((CodecVerb(Access, Pin, VerbGetPinSense, 0) and PinSensePresence) <> 0);
end;

{ alc225_init's second half: a plugged headphone's pin and amplifier
  come up with the amplifier in low power, then it goes to high. }
procedure PowerPluggedHeadphones(constref Access: THdAudioCodecAccess; HeadphonePin: LongWord;
  Delay: TDelayRoutine);
var
  FirstPlugged, SecondPlugged: Boolean;
begin
  if HeadphonePin = 0 then
    HeadphonePin := RealtekHeadphonePin;
  Pause(Delay, 30);
  FirstPlugged := HeadphonePlugged(Access, HeadphonePin);
  SecondPlugged := HeadphonePlugged(Access, SecondHeadphonePin);
  if not FirstPlugged and not SecondPlugged then
    Exit;
  Pause(Delay, 2);
  UpdateCoefficient(Access, ExtraCoefficientNode, $04, $0007, $1);
  if FirstPlugged then
    CodecVerb(Access, HeadphonePin, VerbSetPinControl, PinControlOutput);
  if SecondPlugged then
    CodecVerb(Access, SecondHeadphonePin, VerbSetPinControl, PinControlOutput);
  Pause(Delay, 75);
  if FirstPlugged then
    CodecShortVerb(Access, HeadphonePin, VerbSetAmplifier, AmplifierOutUnmute);
  if SecondPlugged then
    CodecShortVerb(Access, SecondHeadphonePin, VerbSetAmplifier, AmplifierOutUnmute);
  Pause(Delay, 75);
  Update(Access, $4A, 3 shl 10, 0);
  UpdateCoefficient(Access, ExtraCoefficientNode, $04, $0007, $4);
end;

procedure TurnOnEapd(constref Access: THdAudioCodecAccess);
var
  Index: Integer;
begin
  for Index := 0 to High(EapdPins) do
    if (WidgetType(Access, EapdPins[Index]) = WidgetTypePin) and
       ((PinCapabilities(Access, EapdPins[Index]) and PinHasExternalAmplifier) <> 0) then
      CodecVerb(Access, EapdPins[Index], VerbSetExternalAmplifier, 2);
end;

procedure StartRealtekCodec(constref Access: THdAudioCodecAccess; DeviceId: Word; HeadphonePin: LongWord;
  Delay: TDelayRoutine);
begin
  HandEapdToVerb(Access, DeviceId);
  if NeedsHeadphoneDepop(DeviceId, ReadCoefficient(Access, RealtekCoefficientNode, 0)) then
  begin
    CalibrateHeadphoneDepop(Access, HeadphonePin, Delay);
    PowerPluggedHeadphones(Access, HeadphonePin, Delay);
  end;
  TurnOnEapd(Access);
end;

end.
