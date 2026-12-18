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
  The rules of a game version's files: a library or an argument with
  "rules" is used only where they allow it. Each rule allows or
  disallows when it applies - its "os" (name, arch, version) matches the
  system and its "features" match what the launcher offers - and the
  last rule that applies decides; with rules and none applying, the
  thing is left out.

  The system is "freepascalos": no rule names it, so what is only for
  Windows, macOS or Linux (their native libraries above all) is left out,
  and what Linux alone may use comes from the system instead (LWJGL's
  native libraries, /usr/local/lib/lwjgl/RELEASE). Builds on the host too
  (tools/McLauncherTest).
}
unit McLauncher.Rules;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Json.Values;

const
  SystemOsName = 'freepascalos';
{$if defined(CPUAARCH64)}
  SystemOsArch = 'arm64';
{$else}
  SystemOsArch = 'x86_64';
{$endif}

type
  TRuleContext = record
    OsName: string;
    OsArch: string;
    { The features the launcher offers (is_demo_user,
      has_custom_resolution, ...): those named are on, all others off. }
    Features: TStringArray;
  end;

{ This system, no feature on. }
function SystemRuleContext: TRuleContext;

{ Whether Rules (an array of rule objects; nil for none) allow a thing
  under Context. }
function RulesAllow(Rules: TJsonArray; constref Context: TRuleContext): Boolean;

implementation

function SystemRuleContext: TRuleContext;
begin
  Result := Default(TRuleContext);
  Result.OsName := SystemOsName;
  Result.OsArch := SystemOsArch;
  Result.Features := nil;
end;

function HasFeature(constref Context: TRuleContext; const Name: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to High(Context.Features) do
    if Context.Features[Index] = Name then
      Exit(True);
end;

{ Whether a rule's "os" matches: every condition given must. A version
  condition (a pattern for Windows' or macOS' version) never matches. }
function OsMatches(Os: TJsonObject; constref Context: TRuleContext): Boolean;
var
  Name: string;
  Arch: string;
begin
  Name := Os.GetString('name', '');
  if (Name <> '') and (Name <> Context.OsName) then
    Exit(False);
  Arch := Os.GetString('arch', '');
  if (Arch <> '') and (Arch <> Context.OsArch) then
    Exit(False);
  Result := not Os.Contains('version');
end;

function FeaturesMatch(Features: TJsonObject; constref Context: TRuleContext): Boolean;
var
  Index: Integer;
  Wanted: TJsonValue;
begin
  for Index := 0 to Features.Count - 1 do
  begin
    Wanted := Features.ValueAt[Index];
    if not Wanted.IsBoolean then
      Exit(False);
    if Wanted.AsBoolean <> HasFeature(Context, Features.Keys[Index]) then
      Exit(False);
  end;
  Result := True;
end;

function RuleApplies(Rule: TJsonObject; constref Context: TRuleContext): Boolean;
var
  Os: TJsonObject;
  Features: TJsonObject;
begin
  Os := Rule.GetObject('os');
  if (Os <> nil) and not OsMatches(Os, Context) then
    Exit(False);
  Features := Rule.GetObject('features');
  if (Features <> nil) and not FeaturesMatch(Features, Context) then
    Exit(False);
  Result := True;
end;

function RulesAllow(Rules: TJsonArray; constref Context: TRuleContext): Boolean;
var
  Index: Integer;
  Rule: TJsonObject;
begin
  if (Rules = nil) or (Rules.Count = 0) then
    Exit(True);
  Result := False;
  for Index := 0 to Rules.Count - 1 do
  begin
    if not Rules[Index].IsObject then
      Continue;
    Rule := Rules[Index].AsObject;
    if RuleApplies(Rule, Context) then
      Result := Rule.GetString('action', '') = 'allow';
  end;
end;

end.
