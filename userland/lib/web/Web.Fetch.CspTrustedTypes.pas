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
  The Content Security Policy directives of Trusted Types:

    require-trusted-types-for 'script'   the injection sinks take
                                         trusted values only (a string
                                         is a violation, reported as
                                         "trusted-types-sink" with the
                                         sample "SINK|text")
    trusted-types NAME... ['allow-duplicates'] | 'none' | *
                                         the policies createPolicy may
                                         make (a violation is reported
                                         as "trusted-types-policy" with
                                         the policy's name)

  Every policy is checked; each one violated reports, and only enforced
  ones block.
}
unit Web.Fetch.CspTrustedTypes;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Fetch.Requests;

{ A policy of the client (report-only ones too) requires trusted types
  for script ("Does sink type require trusted types?"). }
function CspRequiresTrustedTypes(Client: TFetchClient): Boolean;
{ "Should sink type mismatch violation be blocked by CSP?": Sink (as
  "Element innerHTML") was given Text, a string. }
function CspBlocksTrustedTypesSink(Client: TFetchClient; const Sink, Text: string): Boolean;
{ "Should Trusted Type policy creation be blocked by CSP?": Created are
  the names of the policies made so far. }
function CspBlocksTrustedTypePolicy(Client: TFetchClient; const Name: string; const Created: TStringArray): Boolean;

implementation

uses
  Web.Fetch.ContentSecurityPolicy,
  Web.Fetch.CspSources,
  Web.Fetch.CspChecks;

const
  SampleLength = 40;

function RequiresForScript(Policy: TCspPolicy): Boolean;
var
  Values: TStringArray;
begin
  Result := Policy.DirectiveValues('require-trusted-types-for', Values) and
    SourceListHasKeyword(Values, '''script''');
end;

function CspRequiresTrustedTypes(Client: TFetchClient): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Client = nil) or (Client.Csp.Count = 0) then
    Exit;
  for Index := 0 to Client.Csp.Count - 1 do
    if RequiresForScript(Client.Csp[Index]) then
      Exit(True);
end;

function CspBlocksTrustedTypesSink(Client: TFetchClient; const Sink, Text: string): Boolean;
var
  Index: Integer;
  Policy: TCspPolicy;
  Sample: string;
begin
  Result := False;
  if (Client = nil) or (Client.Csp.Count = 0) then
    Exit;
  Sample := Sink + '|' + Copy(Text, 1, SampleLength);
  for Index := 0 to Client.Csp.Count - 1 do
  begin
    Policy := Client.Csp[Index];
    if not RequiresForScript(Policy) then
      Continue;
    ReportCspViolation(Client, Policy, 'require-trusted-types-for', 'trusted-types-sink', Sample, nil, '', 0, 0);
    if Policy.Disposition = CspEnforce then
      Result := True;
  end;
end;

function Contains(const List: TStringArray; const Name: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(List) do
    if List[Index] = Name then
      Exit(True);
  Result := False;
end;

{ Whether the trusted-types directive's Values forbid making Name. }
function PolicyNameViolates(const Values: TStringArray; const Name: string; const Created: TStringArray): Boolean;
var
  Index: Integer;
  OnlyNone: Boolean;
begin
  OnlyNone := Length(Values) > 0;
  for Index := 0 to High(Values) do
    if LowerCase(Values[Index]) <> '''none''' then
      OnlyNone := False;
  if OnlyNone then
    Exit(True);
  if Contains(Created, Name) and not SourceListHasKeyword(Values, '''allow-duplicates''') then
    Exit(True);
  Result := not Contains(Values, Name) and not Contains(Values, '*');
end;

function CspBlocksTrustedTypePolicy(Client: TFetchClient; const Name: string; const Created: TStringArray): Boolean;
var
  Index: Integer;
  Policy: TCspPolicy;
  Values: TStringArray;
begin
  Result := False;
  if (Client = nil) or (Client.Csp.Count = 0) then
    Exit;
  for Index := 0 to Client.Csp.Count - 1 do
  begin
    Policy := Client.Csp[Index];
    if not Policy.DirectiveValues('trusted-types', Values) then
      Continue;
    if not PolicyNameViolates(Values, Name, Created) then
      Continue;
    ReportCspViolation(Client, Policy, 'trusted-types', 'trusted-types-policy', Copy(Name, 1, SampleLength), nil,
      '', 0, 0);
    if Policy.Disposition = CspEnforce then
      Result := True;
  end;
end;

end.
