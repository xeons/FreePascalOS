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

{ Linux's start-up of the Framework 16's ALC295 (alc_fill_eapd_coef,
  alc285_hp_init, alc225_init, alc_auto_setup_eapd) on the model: the
  coefficients it leaves and the verbs it sends. }
unit RealtekInitChecks;

{$mode objfpc}
{$H+}

interface

procedure TestRealtekStart;

implementation

uses
  SysUtils,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.RealtekInit,
  HdAudioModel;

var
  Slept: LongWord;

procedure CountSleep(Milliseconds: LongWord);
begin
  Inc(Slept, Milliseconds);
end;

procedure TestRealtekStart;
var
  Writes: string;
begin
  BuildFrameworkCodec;
  { As a BIOS might leave them. }
  Model.Coefficients[0, $10] := $0220;
  Model.Coefficients[0, $36] := $2600;
  Model.Coefficients[0, $67] := $8001;
  Model.Coefficients[0, $38] := $0010;
  Model.Coefficients[0, $0D] := $0110;
  Model.Widgets[PinSpeaker].PinCapabilities := Model.Widgets[PinSpeaker].PinCapabilities or PinHasExternalAmplifier;
  ClearLog;
  HandEapdToVerb(Access, $0295);
  Check(LoggedCoefficientWrites = '20:67=3001 20:36=0600 20:10=0020',
    'ALC295: EAPD by verb (67h nibble 3, 36h bit 13 and 10h bit 9 cleared): ' + LoggedCoefficientWrites);
  Check(NeedsHeadphoneDepop($0295, 0) and NeedsHeadphoneDepop($0285, 0) and not NeedsHeadphoneDepop($0285, $10) and
    not NeedsHeadphoneDepop($0287, 0) and not NeedsHeadphoneDepop($0256, 0),
    'the depop: ALC225 family, not the ALC245 or ALC287 variants');

  BuildFrameworkCodec;
  Model.Coefficients[0, $38] := $0010;
  Model.Coefficients[0, $0D] := $0110;
  Model.Coefficients[0, $36] := $4000;
  Model.Widgets[PinSpeaker].PinCapabilities := Model.Widgets[PinSpeaker].PinCapabilities or PinHasExternalAmplifier;
  Slept := 0;
  ClearLog;
  StartRealtekCodec(Access, $0295, PinHeadphone, @CountSleep);
  Writes := LoggedCoefficientWrites;
  Check(Pos('20:10=0000 58:00=1888 20:4A=8000', Writes) > 0,
    'EAPD by verb, then the depop: 58h:00 its default, the detection reset: ' + Writes);
  Check(Pos('20:67=0000 58:00=7880 58:0F=F049 58:03=00C0 58:00=F888', Writes) > 0,
    'depop: by hand, then started: ' + Writes);
  { The model keeps F888 (busy): twenty polls of 50 ms. }
  Check(Pos('58:00=F888 20:38=0010 20:0D=0110 20:36=4000', Writes) > 0,
    'depop: the result written back, 38h, 0Dh and 36h restored: ' + Writes);
  Check(Model.Coefficients[0, $4A] and $8000 = 0, 'depop: the headphone detection out of reset');
  Check(Slept = 130 + 10 + 20 * 50 + 50 + 30, Format('depop: Linux''s delays, a second of polls at most (%d ms)',
    [Slept]));
  Check(Pos('707=00', LoggedVerbsTo(PinHeadphone)) > 0, 'depop: the headphone pin off during it');
  Check(Model.Widgets[PinSpeaker].ExternalAmplifier = 2, 'EAPD on for the speaker pin (14h)');
  Check(LoggedVerbsTo(PinUnused) = '', 'no EAPD for a pin out of Linux''s list or without the line');

  { Headphones plugged at start: powered up low, then high. }
  BuildFrameworkCodec;
  Model.Widgets[PinHeadphone].Sense := PinSensePresence;
  ClearLog;
  StartRealtekCodec(Access, $0295, PinHeadphone, nil);
  Writes := LoggedCoefficientWrites;
  Check(Pos('57:04=0001', Writes) > 0, 'headphones plugged: the amplifier in low power: ' + Writes);
  Check(Copy(Writes, Length(Writes) - 9, 10) = '57:04=0004', 'and then high power: ' + Writes);
  Check(Model.Widgets[PinHeadphone].PinControl = PinControlOutput, 'headphones plugged: the pin an output');
  Check((Model.Widgets[PinHeadphone].Amplifier and $80) = 0, 'and unmuted');

  { Another codec: only its own EAPD coefficient. }
  BuildFrameworkCodec;
  Model.Coefficients[0, $10] := $8200;
  ClearLog;
  StartRealtekCodec(Access, $0294, 0, nil);
  Check(LoggedCoefficientWrites = '20:10=0200', 'ALC294: 10h bit 15 cleared, no depop: ' + LoggedCoefficientWrites);
end;

end.
