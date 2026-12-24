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
  The driver service's raw USB access rules (Driver.UsbAccessRules,
  /etc/drivers/usb-access; docs/architecture/driver-framework-user-
  mode-u3.md, "Raw access"): VID:PID, VID:*, class=XX and *, case and
  white space, comments, a line with too many words, the user's groups.
}
unit UsbAccessRulesTests;

{$mode objfpc}{$H+}

interface

procedure TestUsbAccessRules;

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Driver.UsbAccessRules;

function Target(Vendor, Product: Word; InterfaceClass: Byte): TUsbAccessTarget;
begin
  Result.Vendor := Vendor;
  Result.Product := Product;
  Result.InterfaceClass := InterfaceClass;
end;

procedure TestUsbAccessRules;
var
  Rules: TStringList;
  Rule: string;
  Mtp, Other: TUsbAccessTarget;
begin
  Mtp := Target($46F4, $0004, $06);
  Other := Target($1234, $5678, $FF);
  Check(UsbRuleMatches('46f4:0004', Mtp), 'access rule: VID:PID matches');
  Check(UsbRuleMatches('46F4:0004', Mtp), 'access rule: hexadecimal in capitals');
  Check(not UsbRuleMatches('46f4:0005', Mtp), 'access rule: another product does not match');
  Check(UsbRuleMatches('46f4:*', Mtp), 'access rule: VID:* matches every product');
  Check(not UsbRuleMatches('46f5:*', Mtp), 'access rule: VID:* of another vendor does not');
  Check(UsbRuleMatches('class=06', Mtp) and not UsbRuleMatches('class=06', Other),
    'access rule: class=XX matches the interface class');
  Check(UsbRuleMatches('*', Other), 'access rule: * matches anything');
  Check(not UsbRuleMatches('46f4', Mtp) and not UsbRuleMatches('class=zz', Mtp) and
    not UsbRuleMatches('10000:0004', Mtp) and not UsbRuleMatches('', Mtp),
    'access rule: malformed WHATs match nothing');
  Rules := TStringList.Create;
  try
    Rules.Add('# a comment');
    Rules.Add('');
    Rules.Add('1234:5678 developers extra   # three words: ignored');
    Rules.Add('  46f4:0004'#9'cameras  # tab and comment');
    Rules.Add('class=ff usb');
    Check(UsbAccessAllowed(Rules, Mtp, ['user', 'cameras'], Rule) and (Rule = '46f4:0004 cameras'),
      'access rules: a group of the user matches (the rule given back: ' + Rule + ')');
    Check(not UsbAccessAllowed(Rules, Mtp, ['user', 'usb'], Rule) and (Rule = ''),
      'access rules: no rule for the user''s groups: refused');
    Check(UsbAccessAllowed(Rules, Other, ['usb'], Rule) and (Rule = 'class=ff usb'),
      'access rules: the class rule for a vendor-specific interface');
    Check(not UsbAccessAllowed(Rules, Other, ['developers'], Rule),
      'access rules: a line with three words is ignored');
    Check(not UsbAccessAllowed(Rules, Mtp, [], Rule), 'access rules: a user in no group: refused');
  finally
    Rules.Free;
  end;
  Check(not UsbAccessAllowed(nil, Mtp, ['usb'], Rule), 'access rules: no file: refused');
end;

end.
