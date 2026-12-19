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
  Which touches are not a finger meaning it, as libinput and Windows
  judge them:

    - the pad says so: a precision touchpad clears a contact's
      confidence for a palm (from then on the touch is ignored);
    - it is large: wider or taller than 25 mm (pads that report the
      contact's size);
    - it starts at the pad's left or right side (an eighth of its
      width, at most 8 mm): a palm resting while typing. It counts after
      all if it moves out towards the middle within 200 ms;
    - it starts while typing (a key within the typing delay).

  An ignored touch stays so until it lifts: it moves nothing, taps
  nothing and is not counted.
}
unit Server.TouchpadPalms;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes;

type
  TPalmRules = record
    Rejecting: Boolean;
    { The pad reports confidence, contact size. }
    HasConfidence: Boolean;
    HasSize: Boolean;
    PadWidth: LongInt;
    { The right side is for edge scrolling: not a palm zone. }
    RightEdgeScrolls: Boolean;
    OffWhileTyping: Boolean;
    TypingDelay: LongInt;
    LastKeyTime: QWord;
    HasTyped: Boolean;
  end;

const
  LargeContact = 2500;
  EdgeEscapeMilliseconds = 200;

{ Whether a touch starting now (Track just filled in) is ignored. }
function IgnoredAtStart(constref Rules: TPalmRules; constref Track: TFingerTrack; Time: QWord): Boolean;
{ Whether a touch that counted so far must be ignored from now on. }
function BecomesIgnored(constref Rules: TPalmRules; constref Track: TFingerTrack): Boolean;
{ A touch begun in a side zone, still undecided: counts again if it has
  left the zone towards the middle within EdgeEscapeMilliseconds. }
function EscapedEdge(constref Rules: TPalmRules; constref Track: TFingerTrack; Time: QWord): Boolean;
function EdgeZoneWidth(PadWidth: LongInt): LongInt;
function InSideZone(constref Rules: TPalmRules; X: LongInt): Boolean;

implementation

const
  MaximumEdgeZone = 800;

function EdgeZoneWidth(PadWidth: LongInt): LongInt;
begin
  Result := PadWidth div 8;
  if Result > MaximumEdgeZone then
    Result := MaximumEdgeZone;
end;

function InSideZone(constref Rules: TPalmRules; X: LongInt): Boolean;
var
  Zone: LongInt;
begin
  Zone := EdgeZoneWidth(Rules.PadWidth);
  Result := (X < Zone) or (not Rules.RightEdgeScrolls and (X > Rules.PadWidth - Zone));
end;

function IsLarge(constref Rules: TPalmRules; constref Track: TFingerTrack): Boolean;
begin
  Result := Rules.HasSize and ((Track.Width > LargeContact) or (Track.Height > LargeContact));
end;

function IgnoredAtStart(constref Rules: TPalmRules; constref Track: TFingerTrack; Time: QWord): Boolean;
begin
  Result := True;
  if Rules.OffWhileTyping and Rules.HasTyped and (Time < Rules.LastKeyTime + QWord(Rules.TypingDelay)) then
    Exit;
  if Rules.Rejecting then
  begin
    if Rules.HasConfidence and not Track.Confident then
      Exit;
    if IsLarge(Rules, Track) then
      Exit;
  end;
  Result := False;
end;

function BecomesIgnored(constref Rules: TPalmRules; constref Track: TFingerTrack): Boolean;
begin
  Result := Rules.Rejecting and ((Rules.HasConfidence and not Track.Confident) or IsLarge(Rules, Track));
end;

function EscapedEdge(constref Rules: TPalmRules; constref Track: TFingerTrack; Time: QWord): Boolean;
begin
  Result := (Time <= Track.DownTime + EdgeEscapeMilliseconds) and not InSideZone(Rules, Track.X);
end;

end.
