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

  The order of the checks is translated from uBlock Origin
  (https://github.com/gorhill/uBlock, src/js/pagestore.js,
  filterRequest), Copyright (C) 2014-present Raymond Hill, under the GNU
  General Public License version 3.
}

{
  What the user decided beyond the filter lists, as a content process
  applies it (the "policy"): trusted sites, per-site switches, dynamic
  rules and the large media size, and how they judge a request before
  the static filters do (uBO's filterRequest):

    1. the page's site is trusted: nothing is blocked at all;
    2. a font while "no-remote-fonts" is on for the page: blocked;
    3. a script while "no-scripting" is on for the page: blocked;
    4. the dynamic rules (source: the page's hostname): block, allow
       (the static filters are not asked) or noop;
    5. otherwise the static filters decide.

  The policy travels from the browser to its content processes as text
  (EncodePolicy): "[settings]", "[trusted]" and "[rules]" sections, the
  rules in "My rules" syntax.
}
unit ContentBlocking.Firewall;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  ContentBlocking.RequestTypes,
  ContentBlocking.DynamicRules,
  ContentBlocking.SiteSwitches,
  ContentBlocking.TrustedSites;

const
  { uBO's default limit for "no-large-media", in kilobytes. }
  DefaultLargeMediaKilobytes = 50;

type
  TFirewallVerdict = (FirewallNone, FirewallBlock, FirewallAllow, FirewallNoop, FirewallTrusted);

  { A set of dynamic rules and switches ("My rules" text). }
  TRuleSet = class
  private
    FRules: TDynamicRules;
    FSwitches: TSiteSwitches;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure Assign(Other: TRuleSet);
    { Switch lines then rule lines, each sorted. }
    function ToLines: TStringArray;
    function ToText: string;
    { Replaces the set with Text's rules (lines that are neither go). }
    procedure SetText(const Text: string);
    { Adds one line (a switch or a rule); False when it is neither. }
    function AddLine(const Line: string): Boolean;
    function RemoveLine(const Line: string): Boolean;
    { Copies from Other what the pop-up of the site shows (uBO's commit
      and revert of a site): its switches and its rules with the given
      destinations. }
    function CopySiteFrom(Other: TRuleSet; const Hostname: string; const Destinations: array of string): Boolean;
    function SameSiteAs(Other: TRuleSet; const Hostname: string; const Destinations: array of string): Boolean;
    property Rules: TDynamicRules read FRules;
    property Switches: TSiteSwitches read FSwitches;
  end;

  TFirewallPolicy = class
  private
    FRuleSet: TRuleSet;
    FTrusted: TTrustedSites;
    FLargeMediaKilobytes: LongInt;
    FEnabled: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Assign(Other: TFirewallPolicy);
    { uBO's filterRequest before the static filters: TabUrl is the
      top-level page's (its hostname is the rules' source). RuleText
      tells what decided (for the logger). }
    function Judge(const TabUrl, TabHostname, RequestHostname: string; Kind: TRequestType;
      out RuleText: string): TFirewallVerdict;
    function IsTrusted(const TabUrl: string): Boolean;
    function SwitchOn(Switch: TSiteSwitch; const TabHostname: string): Boolean;
    function Encode: string;
    procedure Decode(const Text: string);
    property RuleSet: TRuleSet read FRuleSet;
    property Trusted: TTrustedSites read FTrusted;
    property LargeMediaKilobytes: LongInt read FLargeMediaKilobytes write FLargeMediaKilobytes;
    { Off: the blocker is switched off, every page is as if trusted. }
    property Enabled: Boolean read FEnabled write FEnabled;
  end;

{ uBO's name of a request type, as dynamic rules see it ("script",
  "sub_frame", "image"...). }
function DynamicTypeOfRequest(Kind: TRequestType): string;

implementation

function DynamicTypeOfRequest(Kind: TRequestType): string;
begin
  case Kind of
    RequestScript: Result := 'script';
    RequestSubFrame: Result := 'sub_frame';
    RequestObject: Result := 'object';
    RequestImage: Result := 'image';
    RequestStylesheet: Result := 'stylesheet';
    RequestXhr: Result := 'xmlhttprequest';
    RequestFont: Result := 'font';
    RequestMedia: Result := 'media';
    RequestWebSocket: Result := 'websocket';
    RequestPing: Result := 'ping';
    RequestMainFrame: Result := 'main_frame';
    RequestInlineScript: Result := 'inline-script';
  else
    Result := 'other';
  end;
end;

constructor TRuleSet.Create;
begin
  inherited Create;
  FRules := TDynamicRules.Create;
  FSwitches := TSiteSwitches.Create;
end;

destructor TRuleSet.Destroy;
begin
  FRules.Free;
  FSwitches.Free;
  inherited Destroy;
end;

procedure TRuleSet.Clear;
begin
  FRules.Clear;
  FSwitches.Clear;
end;

procedure TRuleSet.Assign(Other: TRuleSet);
begin
  FRules.Assign(Other.FRules);
  FSwitches.Assign(Other.FSwitches);
end;

function TRuleSet.ToLines: TStringArray;
var
  SwitchLines, RuleLines: TStringArray;
  Index: Integer;
begin
  SwitchLines := FSwitches.ToLines;
  RuleLines := FRules.ToLines;
  Result := nil;
  SetLength(Result, Length(SwitchLines) + Length(RuleLines));
  for Index := 0 to High(SwitchLines) do
    Result[Index] := SwitchLines[Index];
  for Index := 0 to High(RuleLines) do
    Result[Length(SwitchLines) + Index] := RuleLines[Index];
end;

function TRuleSet.ToText: string;
var
  Lines: TStringArray;
  Index: Integer;
begin
  Result := '';
  Lines := ToLines;
  for Index := 0 to High(Lines) do
    Result := Result + Lines[Index] + #10;
end;

function TRuleSet.AddLine(const Line: string): Boolean;
begin
  Result := FSwitches.AddRuleLine(Line) or FRules.AddRuleLine(Line);
end;

function TRuleSet.RemoveLine(const Line: string): Boolean;
begin
  Result := FSwitches.RemoveRuleLine(Line) or FRules.RemoveRuleLine(Line);
end;

procedure TRuleSet.SetText(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
begin
  Clear;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
      AddLine(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

function TRuleSet.CopySiteFrom(Other: TRuleSet; const Hostname: string; const Destinations: array of string): Boolean;
var
  RulesChanged, SwitchesChanged: Boolean;
begin
  RulesChanged := FRules.CopyRulesFor(Other.FRules, Hostname, Destinations);
  SwitchesChanged := FSwitches.CopyRulesFor(Other.FSwitches, Hostname);
  Result := RulesChanged or SwitchesChanged;
end;

function TRuleSet.SameSiteAs(Other: TRuleSet; const Hostname: string; const Destinations: array of string): Boolean;
begin
  Result := FRules.HasSameRulesFor(Other.FRules, Hostname, Destinations) and
    FSwitches.HasSameRulesFor(Other.FSwitches, Hostname);
end;

constructor TFirewallPolicy.Create;
begin
  inherited Create;
  FRuleSet := TRuleSet.Create;
  FTrusted := TTrustedSites.Create;
  FLargeMediaKilobytes := DefaultLargeMediaKilobytes;
  FEnabled := True;
end;

destructor TFirewallPolicy.Destroy;
begin
  FRuleSet.Free;
  FTrusted.Free;
  inherited Destroy;
end;

procedure TFirewallPolicy.Assign(Other: TFirewallPolicy);
begin
  FRuleSet.Assign(Other.FRuleSet);
  FTrusted.Assign(Other.FTrusted);
  FLargeMediaKilobytes := Other.FLargeMediaKilobytes;
  FEnabled := Other.FEnabled;
end;

function TFirewallPolicy.IsTrusted(const TabUrl: string): Boolean;
begin
  Result := not FEnabled or ((TabUrl <> '') and FTrusted.IsTrusted(TabUrl));
end;

function TFirewallPolicy.SwitchOn(Switch: TSiteSwitch; const TabHostname: string): Boolean;
begin
  Result := FRuleSet.Switches.IsOn(Switch, TabHostname);
end;

function TFirewallPolicy.Judge(const TabUrl, TabHostname, RequestHostname: string; Kind: TRequestType;
  out RuleText: string): TFirewallVerdict;
var
  Action: TDynamicAction;
begin
  RuleText := '';
  if IsTrusted(TabUrl) then
    Exit(FirewallTrusted);
  if (Kind = RequestFont) and SwitchOn(SwitchNoRemoteFonts, TabHostname) then
  begin
    RuleText := FRuleSet.Switches.LastRuleText;
    Exit(FirewallBlock);
  end;
  if (Kind = RequestScript) and SwitchOn(SwitchNoScripting, TabHostname) then
  begin
    RuleText := FRuleSet.Switches.LastRuleText;
    Exit(FirewallBlock);
  end;
  { A top-level document is never judged by dynamic rules (uBO's
    firewall has no main_frame type). }
  if Kind = RequestMainFrame then
    Exit(FirewallNone);
  Action := FRuleSet.Rules.Evaluate(TabHostname, RequestHostname, DynamicTypeOfRequest(Kind));
  case Action of
    DynamicBlock: Result := FirewallBlock;
    DynamicAllow: Result := FirewallAllow;
    DynamicNoop: Result := FirewallNoop;
  else
    Result := FirewallNone;
  end;
  if Result <> FirewallNone then
    RuleText := FRuleSet.Rules.LastRuleText;
end;

function TFirewallPolicy.Encode: string;
begin
  Result := '[settings]'#10'large-media-size: ' + IntToStr(FLargeMediaKilobytes) + #10 +
    'blocking: ' + BoolToStr(FEnabled, 'on', 'off') + #10 +
    '[trusted]'#10 + FTrusted.ToText + #10 + '[rules]'#10 + FRuleSet.ToText;
end;

procedure TFirewallPolicy.Decode(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
  Line, Section: string;
begin
  FRuleSet.Clear;
  FTrusted.Clear;
  FLargeMediaKilobytes := DefaultLargeMediaKilobytes;
  FEnabled := True;
  Section := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[Index]);
      if (Line <> '') and (Line[1] = '[') and (Line[Length(Line)] = ']') then
      begin
        Section := Line;
        Continue;
      end;
      if Section = '[settings]' then
      begin
        if Copy(Line, 1, 17) = 'large-media-size:' then
          FLargeMediaKilobytes := StrToIntDef(Trim(Copy(Line, 18, Length(Line))), DefaultLargeMediaKilobytes)
        else if Line = 'blocking: off' then
          FEnabled := False;
      end
      else if Section = '[trusted]' then
        FTrusted.AddLine(Line)
      else if Section = '[rules]' then
        FRuleSet.AddLine(Line);
    end;
  finally
    Lines.Free;
  end;
end;

end.
