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
  Which microphone an analog codec's input records from, when it has a
  built-in one and one on a jack.

  - A microphone jack that detects presence: the jack's while
    something is plugged in, the built-in one otherwise (Linux's
    generic parser's auto-mic, check_auto_mic_availability).
  - A headset microphone (a combo jack's microphone pole, which has no
    detection of its own; Linux's is_headset_mic, sequence Ch): the
    headset's while the headphone jack has a plug, the built-in one
    otherwise. Linux leaves this to the capture source control, which
    PipeWire switches when the headphone jack's port becomes
    available; here the codec driver switches.
  - Anything else: the first input path, as before.

  Plain Pascal (tools/HdAudioTest).
}
unit Drivers.HdAudio.InputChoice;

{$mode objfpc}

interface

uses
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks;

const
  HeadsetMicrophoneSequence = $C;

type
  TInputChoice = record
    Internal: LongWord;
    External: LongWord;
    ExternalDetectable: Boolean;
    { External is a headset microphone: it follows the headphone jack. }
    FollowsHeadphone: Boolean;
  end;

{ The built-in and the jack microphone; Headset: the codec has a headset
  mode, its headset microphone is the jack one. }
procedure FindInputChoice(constref Access: THdAudioCodecAccess; Overrides: PPinOverrides; Headset: Boolean;
  out Choice: TInputChoice);
{ The pin to record from, 0 when the codec has nothing to choose
  between (the first input path is kept). }
function WantedInputPin(constref Choice: TInputChoice; ExternalPresent, HeadphonePresent: Boolean): LongWord;

implementation

procedure FindInputChoice(constref Access: THdAudioCodecAccess; Overrides: PPinOverrides; Headset: Boolean;
  out Choice: TInputChoice);
var
  Group: LongWord;
  Nodes: LongWord;
  Step: LongWord;
  Node: LongWord;
  Configuration: LongWord;
  Capabilities: LongWord;
  Connectivity: LongWord;
  HeadsetCandidate: LongWord;
begin
  Choice.Internal := 0;
  Choice.External := 0;
  Choice.ExternalDetectable := False;
  Choice.FollowsHeadphone := False;
  HeadsetCandidate := 0;
  Group := AudioFunctionGroup(Access);
  if Group = 0 then
    Exit;
  Nodes := CodecParameter(Access, Group, ParameterNodeCount);
  for Step := 1 to SubordinateCount(Nodes) do
  begin
    Node := FirstSubordinate(Nodes) + Step - 1;
    if (WidgetType(Access, Node) <> WidgetTypePin) or ((WidgetCapabilities(Access, Node) and WidgetIsDigital) <> 0) then
      Continue;
    Capabilities := PinCapabilities(Access, Node);
    Configuration := EffectivePinConfiguration(Access, Node, Overrides);
    Connectivity := PortConnectivity(Configuration);
    if ((Capabilities and PinCanInput) = 0) or (Connectivity = PortNone) or
       (DefaultDevice(Configuration) <> DeviceMicrophone) then
      Continue;
    if Connectivity = PortFixed then
    begin
      if Choice.Internal = 0 then
        Choice.Internal := Node;
    end
    else
    begin
      if Choice.External = 0 then
        Choice.External := Node;
      if (HeadsetCandidate = 0) and ((Configuration and $F) = HeadsetMicrophoneSequence) then
        HeadsetCandidate := Node;
    end;
  end;
  if Headset and (HeadsetCandidate <> 0) then
    Choice.External := HeadsetCandidate;
  if Choice.External <> 0 then
  begin
    Choice.ExternalDetectable := JackIsDetectable(EffectivePinConfiguration(Access, Choice.External, Overrides),
      PinCapabilities(Access, Choice.External));
    Choice.FollowsHeadphone := Headset and (HeadsetCandidate <> 0);
  end;
end;

function WantedInputPin(constref Choice: TInputChoice; ExternalPresent, HeadphonePresent: Boolean): LongWord;
begin
  Result := 0;
  if (Choice.Internal = 0) or (Choice.External = 0) then
    Exit;
  if Choice.FollowsHeadphone then
  begin
    if HeadphonePresent then
      Result := Choice.External
    else
      Result := Choice.Internal;
  end
  else if Choice.ExternalDetectable then
  begin
    if ExternalPresent then
      Result := Choice.External
    else
      Result := Choice.Internal;
  end;
end;

end.
