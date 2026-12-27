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
  The driver service's rules for raw USB access (/etc/drivers/usb-access,
  docs/architecture/driver-framework-user-mode-u3.md, "Raw access"):
  which groups' programs may open an interface no driver has, as udev
  rules give a group a device's node on Linux. A line is

    WHAT GROUP

  WHAT is VID:PID (hexadecimal), VID:* (any product of the vendor),
  class=XX (an interface of that class) or * (any device); GROUP a
  group's name. "#" starts a comment. A user may have the interface if
  any line matches it and names one of the user's groups. Root needs no
  rule; classes the system drives are refused by the kernel whatever
  the rules say.

  Plain Pascal: usb-driver-replay-test checks it.
}
unit Driver.UsbAccessRules;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes;

const
  UsbAccessRulesFile = '/etc/drivers/usb-access';

type
  TUsbAccessTarget = record
    Vendor: Word;
    Product: Word;
    InterfaceClass: Byte;
  end;

{ The group a matching line names, for a target; Groups are the user's
  groups' names. True if one of them may. }
function UsbAccessAllowed(Rules: TStrings; constref Target: TUsbAccessTarget; const Groups: array of string;
  out Rule: string): Boolean;
{ One line's WHAT matches Target. }
function UsbRuleMatches(const What: string; constref Target: TUsbAccessTarget): Boolean;

implementation

function HexValue(const Text: string; out Value: LongInt): Boolean;
begin
  Result := (Text <> '') and TryStrToInt('$' + Text, Value) and (Value >= 0) and (Value <= $FFFF);
end;

function UsbRuleMatches(const What: string; constref Target: TUsbAccessTarget): Boolean;
var
  Colon: Integer;
  Vendor: LongInt;
  Product: LongInt;
  ClassCode: LongInt;
  Lower: string;
begin
  Result := False;
  Lower := LowerCase(Trim(What));
  if Lower = '*' then
    Exit(True);
  if Copy(Lower, 1, 6) = 'class=' then
  begin
    if HexValue(Copy(Lower, 7, MaxInt), ClassCode) and (ClassCode <= $FF) then
      Result := ClassCode = Target.InterfaceClass;
    Exit;
  end;
  Colon := Pos(':', Lower);
  if Colon = 0 then
    Exit;
  if not HexValue(Copy(Lower, 1, Colon - 1), Vendor) or (Vendor <> Target.Vendor) then
    Exit;
  if Copy(Lower, Colon + 1, MaxInt) = '*' then
    Exit(True);
  Result := HexValue(Copy(Lower, Colon + 1, MaxInt), Product) and (Product = Target.Product);
end;

function UsbAccessAllowed(Rules: TStrings; constref Target: TUsbAccessTarget; const Groups: array of string;
  out Rule: string): Boolean;
var
  Index: Integer;
  Line: string;
  Hash: Integer;
  Parts: TStringArray;
  Group: string;
begin
  Rule := '';
  Result := False;
  if Rules = nil then
    Exit;
  for Index := 0 to Rules.Count - 1 do
  begin
    Line := Rules[Index];
    Hash := Pos('#', Line);
    if Hash > 0 then
      Line := Copy(Line, 1, Hash - 1);
    Line := Trim(StringReplace(Line, #9, ' ', [rfReplaceAll]));
    if Line = '' then
      Continue;
    Parts := Line.Split([' '], TStringSplitOptions.ExcludeEmpty);
    if (Length(Parts) <> 2) or not UsbRuleMatches(Parts[0], Target) then
      Continue;
    for Group in Groups do
      if Group = Parts[1] then
      begin
        Rule := Line;
        Exit(True);
      end;
  end;
end;

end.
