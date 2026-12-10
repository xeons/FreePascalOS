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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock,
  src/js/hnswitches.js), Copyright (C) 2014-present Raymond Hill, under
  the GNU General Public License version 3.
}

{
  Per-site switches (uBO's DynamicSwitchRuleFiltering), written in "My
  rules" as "no-popups: example.com true". A switch is on or off for a
  site (two bits each, of a bitmap per hostname); a site without its own
  state takes its nearest broader name's, "*" being the default for
  every site.
}
unit ContentBlocking.SiteSwitches;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes;

type
  TSiteSwitch = (SwitchNoStrictBlocking, SwitchNoPopups, SwitchNoCosmeticFiltering, SwitchNoRemoteFonts,
    SwitchNoLargeMedia, SwitchNoCspReports, SwitchNoScripting);

  { 0: no state of its own, 1: on ("true"), 2: off ("false"). }
  TSwitchState = (SwitchUnset, SwitchOn, SwitchOff);

  TSiteSwitches = class
  private
    FSites: TStringList;
    FChanged: Boolean;
    FLastHostname: string;
    FLastSwitch: TSiteSwitch;
    FLastState: TSwitchState;
    function Bits(const Hostname: string): LongWord;
    procedure SetBits(const Hostname: string; Value: LongWord);
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure Assign(Other: TSiteSwitches);
    { The hostname's own state. }
    function State(Switch: TSiteSwitch; const Hostname: string): TSwitchState;
    { Sets the hostname's own state; False when it already was. }
    function SetState(Switch: TSiteSwitch; const Hostname: string; Value: TSwitchState): Boolean;
    { uBO's evaluateZ: on for Hostname (its own state or its nearest
      broader name's). }
    function IsOn(Switch: TSiteSwitch; const Hostname: string): Boolean;
    { uBO's toggleOneZ: makes the switch Value for Hostname, with an own
      state only when the broader names do not already give it. }
    function Toggle(Switch: TSiteSwitch; const Hostname: string; Value: Boolean): Boolean;
    { Toggles and clears the switch's own state of every subdomain
      (uBO's toggleBranchZ). }
    function ToggleBranch(Switch: TSiteSwitch; const Hostname: string; Value: Boolean): Boolean;
    function CopyRulesFor(Other: TSiteSwitches; const Hostname: string): Boolean;
    function HasSameRulesFor(Other: TSiteSwitches; const Hostname: string): Boolean;
    { "no-popups: example.com true"; False when it is not one. }
    function AddRuleLine(const Line: string): Boolean;
    function RemoveRuleLine(const Line: string): Boolean;
    function ToLines: TStringArray;
    procedure AddText(const Text: string);
    { What the last IsOn found, as a rule ('' when nothing). }
    function LastRuleText: string;
    property Changed: Boolean read FChanged write FChanged;
  end;

const
  SiteSwitchNames: array[TSiteSwitch] of string = ('no-strict-blocking', 'no-popups', 'no-cosmetic-filtering',
    'no-remote-fonts', 'no-large-media', 'no-csp-reports', 'no-scripting');

function SiteSwitchOf(const Name: string; out Switch: TSiteSwitch): Boolean;

implementation

uses
  ContentBlocking.HostnameParts,
  ContentBlocking.DynamicRules;

function SiteSwitchOf(const Name: string; out Switch: TSiteSwitch): Boolean;
var
  Candidate: TSiteSwitch;
begin
  for Candidate := Low(TSiteSwitch) to High(TSiteSwitch) do
    if SiteSwitchNames[Candidate] = Name then
    begin
      Switch := Candidate;
      Exit(True);
    end;
  Switch := SwitchNoPopups;
  Result := False;
end;

function SwitchStateOf(const Name: string; out Value: TSwitchState): Boolean;
begin
  Result := True;
  if (Name = 'true') or (Name = 'on') then
    Value := SwitchOn
  else if (Name = 'false') or (Name = 'off') then
    Value := SwitchOff
  else
  begin
    Value := SwitchUnset;
    Result := False;
  end;
end;

constructor TSiteSwitches.Create;
begin
  inherited Create;
  FSites := TStringList.Create;
  FSites.CaseSensitive := True;
  FSites.Sorted := True;
  FSites.Duplicates := dupIgnore;
end;

destructor TSiteSwitches.Destroy;
begin
  FSites.Free;
  inherited Destroy;
end;

procedure TSiteSwitches.Clear;
begin
  if FSites.Count > 0 then
    FChanged := True;
  FSites.Clear;
end;

procedure TSiteSwitches.Assign(Other: TSiteSwitches);
begin
  FSites.Assign(Other.FSites);
  FChanged := True;
end;

function TSiteSwitches.Bits(const Hostname: string): LongWord;
var
  Index: Integer;
begin
  if FSites.Find(Hostname, Index) then
    Result := LongWord(PtrUInt(FSites.Objects[Index]))
  else
    Result := 0;
end;

procedure TSiteSwitches.SetBits(const Hostname: string; Value: LongWord);
var
  Index: Integer;
begin
  if FSites.Find(Hostname, Index) then
  begin
    if Value = 0 then
      FSites.Delete(Index)
    else
      FSites.Objects[Index] := TObject(PtrUInt(Value));
  end
  else if Value <> 0 then
    FSites.AddObject(Hostname, TObject(PtrUInt(Value)));
end;

function TSiteSwitches.State(Switch: TSiteSwitch; const Hostname: string): TSwitchState;
begin
  Result := TSwitchState((Bits(Hostname) shr (Ord(Switch) * 2)) and 3);
end;

function TSiteSwitches.SetState(Switch: TSiteSwitch; const Hostname: string; Value: TSwitchState): Boolean;
var
  Old, New: LongWord;
begin
  Old := Bits(Hostname);
  New := (Old and not (LongWord(3) shl (Ord(Switch) * 2))) or (LongWord(Ord(Value)) shl (Ord(Switch) * 2));
  if New = Old then
    Exit(False);
  SetBits(Hostname, New);
  FChanged := True;
  Result := True;
end;

function TSiteSwitches.IsOn(Switch: TSiteSwitch; const Hostname: string): Boolean;
var
  Names: TStringArray;
  Index: Integer;
  Value: TSwitchState;
begin
  FLastSwitch := Switch;
  FLastState := SwitchUnset;
  FLastHostname := '';
  if FSites.Count = 0 then
    Exit(False);
  Names := DecomposeHostname(Hostname);
  if Length(Names) = 0 then
    Names := TStringArray.Create('*');
  for Index := 0 to High(Names) do
  begin
    Value := State(Switch, Names[Index]);
    if Value = SwitchUnset then
      Continue;
    FLastHostname := Names[Index];
    FLastState := Value;
    Exit(Value = SwitchOn);
  end;
  Result := False;
end;

function TSiteSwitches.LastRuleText: string;
begin
  if FLastState <> SwitchOn then
    Exit('');
  Result := SiteSwitchNames[FLastSwitch] + ': ' + FLastHostname + ' true';
end;

function TSiteSwitches.Toggle(Switch: TSiteSwitch; const Hostname: string; Value: Boolean): Boolean;
begin
  if IsOn(Switch, Hostname) = Value then
    Exit(False);
  { Without its own state first: the broader names may give Value. }
  SetState(Switch, Hostname, SwitchUnset);
  if IsOn(Switch, Hostname) <> Value then
  begin
    if Value then
      SetState(Switch, Hostname, SwitchOn)
    else
      SetState(Switch, Hostname, SwitchOff);
  end;
  FChanged := True;
  Result := True;
end;

function TSiteSwitches.ToggleBranch(Switch: TSiteSwitch; const Hostname: string; Value: Boolean): Boolean;
var
  Index: Integer;
  Candidate: string;
begin
  Toggle(Switch, Hostname, Value);
  for Index := FSites.Count - 1 downto 0 do
  begin
    Candidate := FSites[Index];
    if (Length(Candidate) > Length(Hostname)) and IsHostnameOrSubdomain(Candidate, Hostname) then
      SetState(Switch, Candidate, SwitchUnset);
  end;
  Result := FChanged;
end;

function TSiteSwitches.CopyRulesFor(Other: TSiteSwitches; const Hostname: string): Boolean;
begin
  Result := False;
  if Bits(Hostname) <> Other.Bits(Hostname) then
  begin
    SetBits(Hostname, Other.Bits(Hostname));
    FChanged := True;
    Result := True;
  end;
end;

function TSiteSwitches.HasSameRulesFor(Other: TSiteSwitches; const Hostname: string): Boolean;
begin
  Result := Bits(Hostname) = Other.Bits(Hostname);
end;

function ParseSwitchLine(const Line: string; out Switch: TSiteSwitch; out Hostname: string;
  out Value: TSwitchState): Boolean;
var
  Words: TStringArray;
  Name: string;
begin
  Result := False;
  Hostname := '';
  Words := SplitWords(Trim(Line));
  if Length(Words) < 3 then
    Exit;
  Name := Words[0];
  if (Name = '') or (Name[Length(Name)] <> ':') then
    Exit;
  if not SwitchStateOf(Words[2], Value) then
    Exit;
  if not SiteSwitchOf(Copy(Name, 1, Length(Name) - 1), Switch) then
    Exit;
  Hostname := Words[1];
  Result := IsRuleHostname(Hostname);
end;

function TSiteSwitches.AddRuleLine(const Line: string): Boolean;
var
  Switch: TSiteSwitch;
  Hostname: string;
  Value: TSwitchState;
begin
  Result := ParseSwitchLine(Line, Switch, Hostname, Value);
  if Result then
    SetState(Switch, Hostname, Value);
end;

function TSiteSwitches.RemoveRuleLine(const Line: string): Boolean;
var
  Switch: TSiteSwitch;
  Hostname: string;
  Value: TSwitchState;
begin
  Result := ParseSwitchLine(Line, Switch, Hostname, Value);
  if Result then
    SetState(Switch, Hostname, SwitchUnset);
end;

function TSiteSwitches.ToLines: TStringArray;
const
  StateNames: array[TSwitchState] of string = ('', 'true', 'false');
var
  Index, Count: Integer;
  Switch: TSiteSwitch;
  Value: TSwitchState;
begin
  Result := nil;
  Count := 0;
  for Index := 0 to FSites.Count - 1 do
    for Switch := Low(TSiteSwitch) to High(TSiteSwitch) do
    begin
      Value := State(Switch, FSites[Index]);
      if Value = SwitchUnset then
        Continue;
      SetLength(Result, Count + 1);
      Result[Count] := SiteSwitchNames[Switch] + ': ' + FSites[Index] + ' ' + StateNames[Value];
      Inc(Count);
    end;
end;

procedure TSiteSwitches.AddText(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
begin
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
      AddRuleLine(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

end.
