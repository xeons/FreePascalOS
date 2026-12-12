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
  Dynamic filtering: the rule parser and uBO's precedence (hostname rules
  before type rules, the most specific source first, noop), per-site
  switches, trusted sites, the policy a content process gets, and
  committing and reverting a site's temporary rules.
}
unit ContentBlockingTest.Dynamic;

{$mode objfpc}
{$H+}

interface

procedure RunDynamicTests;

implementation

uses
  SysUtils,
  TestChecks,
  ContentBlocking.RequestTypes,
  ContentBlocking.HostnameParts,
  ContentBlocking.DynamicRules,
  ContentBlocking.SiteSwitches,
  ContentBlocking.TrustedSites,
  ContentBlocking.Firewall;

procedure TestHostnameParts;
var
  Parts: TStringArray;
begin
  Parts := DecomposeHostname('a.b.example.com');
  Check((Length(Parts) = 5) and (Parts[0] = 'a.b.example.com') and (Parts[2] = 'example.com') and
    (Parts[3] = 'com') and (Parts[4] = '*'), 'a hostname broadens to "*"');
  Parts := DecomposeHostname('10.1.2.3');
  Check((Length(Parts) = 5) and (Parts[1] = '10.1.2') and (Parts[3] = '10') and (Parts[4] = '*'),
    'an IPv4 address broadens by its numbers');
  Parts := DecomposeHostname('*');
  Check((Length(Parts) = 1) and (Parts[0] = '*'), '"*" is itself');
  Check(IsThirdPartyTo('www.example.com', 'cdn.other.org'), 'another domain is third party');
  Check(not IsThirdPartyTo('www.example.com', 'static.example.com'), 'the same domain is first party');
  Check(IsThirdPartyTo('example.com', 'notexample.com'), 'a suffix that is not a subdomain is third party');
  Check(not IsThirdPartyTo('*', 'other.org'), '"*" is never third party');
end;

procedure TestRuleParser;
var
  Rules: TDynamicRules;
  Lines: TStringArray;
begin
  Rules := TDynamicRules.Create;
  try
    Check(Rules.AddRuleLine('* * 3p-script block'), 'a type rule parses');
    Check(Rules.AddRuleLine('  example.com   ads.net  *   noop '), 'spaces between words are any run');
    Check(not Rules.AddRuleLine('example.com ads.net 3p block'), 'a hostname rule takes only type "*"');
    Check(not Rules.AddRuleLine('no-popups: example.com true'), 'a switch is no rule');
    Check(not Rules.AddRuleLine('* * script block'), 'an unknown type is refused');
    Check(not Rules.AddRuleLine('* * 3p deny'), 'an unknown action is refused');
    Check(not Rules.AddRuleLine('* * 3p'), 'three words are too few');
    Check(not Rules.AddRuleLine('Example.com * 3p block'), 'an upper case hostname is refused');
    Check(not Rules.AddRuleLine('* example.com/path * block'), 'a destination with a path is refused');
    Lines := Rules.ToLines;
    Check((Length(Lines) = 2) and (Lines[0] = '* * 3p-script block') and (Lines[1] = 'example.com ads.net * noop'),
      'rules are written back sorted');
    Check(Rules.RemoveRuleLine('* * 3p-script block') and (Length(Rules.ToLines) = 1), 'a rule is removed');
    Rules.Clear;
    Rules.AddText('* * 3p block'#10'garbage line'#10'* * image allow'#10);
    Check(Length(Rules.ToLines) = 2, 'text adds its rules and skips other lines');
    Check(Rules.EvaluateCell('*', '*', 'image') = DynamicAllow, 'a cell holds its action');
    Check(Rules.EvaluateCell('*', '*', '3p') = DynamicBlock, 'cells of one pair are separate by type');
  finally
    Rules.Free;
  end;
end;

procedure TestRulePrecedence;
var
  Rules: TDynamicRules;
begin
  Rules := TDynamicRules.Create;
  try
    Rules.AddRuleLine('* * 3p-script block');
    Check(Rules.Evaluate('www.example.com', 'cdn.other.org', 'script') = DynamicBlock,
      'a third-party script is blocked by 3p-script');
    Check(Rules.LastRuleText = '* * 3p-script block', 'the deciding rule is told');
    Check(Rules.Evaluate('www.example.com', 'static.example.com', 'script') = DynamicNone,
      'a first-party script is not');
    Check(Rules.Evaluate('www.example.com', 'cdn.other.org', 'image') = DynamicNone, 'nor a third-party image');

    Rules.AddRuleLine('example.com * 3p-script allow');
    Check(Rules.Evaluate('www.example.com', 'cdn.other.org', 'script') = DynamicAllow,
      'a rule of the site wins over the global one');
    Check(Rules.Evaluate('www.another.net', 'cdn.other.org', 'script') = DynamicBlock,
      'other sites still get the global rule');

    Rules.AddRuleLine('* tracker.org * block');
    Check(Rules.Evaluate('www.example.com', 'pixel.tracker.org', 'script') = DynamicBlock,
      'a hostname rule wins over a type rule, also for subdomains');
    Check(Rules.LastRuleText = '* tracker.org * block', 'the hostname rule is told');

    Rules.AddRuleLine('example.com tracker.org * noop');
    Check(Rules.Evaluate('www.example.com', 'pixel.tracker.org', 'image') = DynamicNoop,
      'noop of the site wins over the global block of the hostname');
    Check(Rules.Evaluate('www.example.com', 'pixel.tracker.org', 'script') = DynamicNoop,
      'and keeps broader type rules from applying');

    Rules.Clear;
    Rules.AddRuleLine('* * 3p block');
    Check(Rules.Evaluate('example.com', 'other.org', 'script') = DynamicBlock, 'a third-party script falls to 3p');
    Check(Rules.Evaluate('example.com', 'other.org', 'xmlhttprequest') = DynamicBlock, '3p takes every type');
    Check(Rules.Evaluate('example.com', 'www.example.com', 'xmlhttprequest') = DynamicNone, 'not first party');
    Rules.AddRuleLine('* * 3p-frame allow');
    Check(Rules.Evaluate('example.com', 'other.org', 'sub_frame') = DynamicAllow, '3p-frame comes before 3p');
    Check(Rules.Evaluate('example.com', 'other.org', 'object') = DynamicAllow, 'objects are frames');
    Rules.AddRuleLine('* * 1p-script block');
    Check(Rules.Evaluate('example.com', 'cdn.example.com', 'script') = DynamicBlock, '1p-script for own scripts');
    Rules.AddRuleLine('* * image block');
    Check(Rules.Evaluate('example.com', 'img.example.com', 'image') = DynamicBlock, 'image for every image');
    Rules.AddRuleLine('* * * block');
    Check(Rules.Evaluate('example.com', 'example.com', 'stylesheet') = DynamicBlock, '"* * *" is the last resort');
    Check(Rules.Evaluate('example.com', '', 'stylesheet') = DynamicNone, 'no destination: nothing');
    Check(Rules.UnsetCell('*', '*', '*') and (Rules.Evaluate('example.com', 'example.com', 'stylesheet') = DynamicNone),
      'unsetting a cell takes its rule away');
  finally
    Rules.Free;
  end;
end;

procedure TestSwitches;
var
  Switches: TSiteSwitches;
  Lines: TStringArray;
begin
  Switches := TSiteSwitches.Create;
  try
    Check(Switches.AddRuleLine('no-popups: * true'), 'a switch line parses');
    Check(Switches.AddRuleLine('no-popups: example.com false'), 'an off switch parses');
    Check(not Switches.AddRuleLine('no-popups example.com true'), 'the name needs its colon');
    Check(not Switches.AddRuleLine('no-ads: example.com true'), 'an unknown switch is refused');
    Check(not Switches.AddRuleLine('no-popups: example.com maybe'), 'an unknown state is refused');
    Check(Switches.IsOn(SwitchNoPopups, 'other.org'), '"*" is the default');
    Check(not Switches.IsOn(SwitchNoPopups, 'example.com'), 'a site can turn it off');
    Check(not Switches.IsOn(SwitchNoPopups, 'www.example.com'), 'and its subdomains follow');
    Check(Switches.LastRuleText = '', 'an off state is no rule that decided');
    Check(not Switches.IsOn(SwitchNoScripting, 'example.com'), 'other switches are apart');

    Switches.Clear;
    Check(Switches.Toggle(SwitchNoScripting, 'a.example.com', True), 'toggling on gives an own state');
    Check(Switches.State(SwitchNoScripting, 'a.example.com') = SwitchOn, 'the state is the site''s');
    Check(Switches.LastRuleText = '', 'nothing evaluated yet');
    Check(Switches.IsOn(SwitchNoScripting, 'b.a.example.com'), 'subdomains get it');
    Check(Switches.LastRuleText = 'no-scripting: a.example.com true', 'and say from where');
    Check(Switches.Toggle(SwitchNoScripting, 'a.example.com', False), 'toggling off');
    Check(Switches.State(SwitchNoScripting, 'a.example.com') = SwitchUnset,
      'off where the broader names are off leaves no state');
    Switches.AddRuleLine('no-large-media: * true');
    Switches.Toggle(SwitchNoLargeMedia, 'video.org', False);
    Check(Switches.State(SwitchNoLargeMedia, 'video.org') = SwitchOff, 'off under an on default is kept');
    Switches.AddRuleLine('no-large-media: www.video.org true');
    Switches.ToggleBranch(SwitchNoLargeMedia, 'video.org', True);
    Check(Switches.State(SwitchNoLargeMedia, 'www.video.org') = SwitchUnset, 'a branch toggle clears subdomains');
    Lines := Switches.ToLines;
    Check((Length(Lines) = 1) and (Lines[0] = 'no-large-media: * true'), 'switches are written back');
  finally
    Switches.Free;
  end;
end;

procedure TestTrustedSites;
var
  Trusted: TTrustedSites;
  Lines: TStringArray;
begin
  Trusted := TTrustedSites.Create;
  try
    Trusted.SetText('example.com'#10'shop.org/cart/*'#10'/^https:\/\/re\.net\/only\//'#10 +
      'Bad Host'#10'# a comment'#10);
    Check(Trusted.IsTrusted('https://www.example.com/page'), 'a hostname trusts its subdomains');
    Check(not Trusted.IsTrusted('https://notexample.com/'), 'but not a longer name');
    Check(Trusted.IsTrusted('https://shop.org/cart/42'), 'a wildcard directive matches inside the URL');
    Check(not Trusted.IsTrusted('https://shop.org/home'), 'and only there');
    Check(Trusted.IsTrusted('https://re.net/only/this'), 'a regex directive');
    Check(not Trusted.IsTrusted('https://re.net/other'), 'a regex directive that does not match');
    Lines := Trusted.ToLines;
    Check((Length(Lines) = 5) and (Pos('# Bad Host', Trusted.ToText) > 0), 'a bad directive is kept as a comment');
    Check(Trusted.Toggle('https://news.site/a?b#c', True, True) = 1, 'trusting one page');
    Check(Trusted.IsTrusted('https://news.site/a?b'), 'its exact URL is trusted');
    Check(not Trusted.IsTrusted('https://news.site/other'), 'other pages are not');
    Check(Trusted.Toggle('https://news.site/a?b', False, False) = -1, 'untrusting removes the directive');
    Check(Trusted.Toggle('https://www.example.com/x', False, False) = -1, 'untrusting a site');
    Check(not Trusted.IsTrusted('https://www.example.com/x'), 'it is no longer trusted');
    Check(Trusted.Toggle('https://shop.org/cart/1', False, False) = -1, 'untrusting a handcrafted directive');
    Check(Pos('# shop.org/cart/*', Trusted.ToText) > 0, 'which is kept as a comment');
    Check(WildcardFound('a*c', 'xxabbbcyy') and not WildcardFound('a*d', 'abc'), 'wildcards');
  finally
    Trusted.Free;
  end;
end;

procedure TestPolicy;
var
  Policy, Copied: TFirewallPolicy;
  Rule: string;
begin
  Policy := TFirewallPolicy.Create;
  Copied := TFirewallPolicy.Create;
  try
    Policy.Trusted.AddLine('trusted.org');
    Policy.RuleSet.AddLine('no-remote-fonts: fonts.net true');
    Policy.RuleSet.AddLine('no-scripting: quiet.net true');
    Policy.RuleSet.AddLine('* * 3p-frame block');
    Policy.RuleSet.AddLine('* cdn.com * allow');
    Policy.LargeMediaKilobytes := 200;
    Check(Policy.Judge('https://trusted.org/', 'trusted.org', 'ads.com', RequestScript, Rule) = FirewallTrusted,
      'a trusted page is left alone');
    Check(Policy.Judge('https://fonts.net/', 'fonts.net', 'fonts.gstatic.com', RequestFont, Rule) = FirewallBlock,
      'no-remote-fonts blocks fonts');
    Check(Rule = 'no-remote-fonts: fonts.net true', 'and says so');
    Check(Policy.Judge('https://quiet.net/', 'quiet.net', 'quiet.net', RequestScript, Rule) = FirewallBlock,
      'no-scripting blocks scripts, first party too');
    Check(Policy.Judge('https://a.org/', 'a.org', 'frames.biz', RequestSubFrame, Rule) = FirewallBlock,
      'dynamic rules judge frames');
    Check(Policy.Judge('https://a.org/', 'a.org', 'cdn.com', RequestSubFrame, Rule) = FirewallAllow,
      'a hostname allow rule wins');
    Check(Policy.Judge('https://a.org/', 'a.org', 'frames.biz', RequestMainFrame, Rule) = FirewallNone,
      'documents are not judged by rules');
    Copied.Decode(Policy.Encode);
    Check(Copied.LargeMediaKilobytes = 200, 'the policy carries the media size');
    Check(Copied.IsTrusted('https://www.trusted.org/x'), 'and the trusted sites');
    Check(Copied.RuleSet.ToText = Policy.RuleSet.ToText, 'and the rules');
  finally
    Policy.Free;
    Copied.Free;
  end;
end;

{ The pop-up's power switch, as the browser runs it: turned off for a
  site, the trusted sites are saved and the policy goes to the content
  processes, which then leave the site's requests, its frames' and
  workers' requests (judged by the tab's page) and its scriptlets and
  cosmetic filters (Policy.IsTrusted of the page) alone; the choice
  survives a restart (the saved text); turned on again, filtering
  comes back. }
procedure TestSiteTurnedOff;
const
  Watch = 'https://www.youtube.com/watch?v=abc#t=1';
var
  Browser, Restarted: TTrustedSites;
  Policy: TFirewallPolicy;
  Saved, Rule: string;

  procedure SendPolicy(Sites: TTrustedSites);
  var
    Sent: TFirewallPolicy;
  begin
    Sent := TFirewallPolicy.Create;
    try
      Sent.Trusted.Assign(Sites);
      Sent.RuleSet.AddLine('* * 3p-script block');
      Policy.Decode(Sent.Encode);
    finally
      Sent.Free;
    end;
  end;

begin
  Browser := TTrustedSites.Create;
  Restarted := TTrustedSites.Create;
  Policy := TFirewallPolicy.Create;
  try
    SendPolicy(Browser);
    Check(Policy.Judge(Watch, 'www.youtube.com', 'ads.example', RequestScript, Rule) = FirewallBlock,
      'site off: filtered before');
    Check(not Policy.IsTrusted(Watch), 'site off: scriptlets run before');
    Check(Browser.Toggle(Watch, False, True) = 1, 'site off: the power switch trusts the site');
    Saved := Browser.ToText;
    Check(Saved = 'www.youtube.com', 'site off: the hostname is saved');
    SendPolicy(Browser);
    Check(Policy.Judge(Watch, 'www.youtube.com', 'ads.example', RequestScript, Rule) = FirewallTrusted,
      'site off: requests are left alone');
    Check(Policy.Judge('https://www.youtube.com/', 'www.youtube.com', 'rr1.googlevideo.com', RequestXhr,
      Rule) = FirewallTrusted, 'site off: a worker''s requests (the tab by origin) too');
    Check(Policy.IsTrusted('https://www.youtube.com/results?search_query=x'), 'site off: every page of it');
    Check(Policy.IsTrusted(Watch), 'site off: no scriptlets or cosmetic filters');
    Check(not Policy.IsTrusted('https://www.example.com/'), 'site off: other sites are still filtered');
    Restarted.SetText(Saved);
    Check(Restarted.IsTrusted(Watch), 'site off: the choice persists');
    Check(Restarted.Toggle(Watch, False, False) = -1, 'site on: the power switch untrusts it');
    Check(Restarted.ToText = '', 'site on: nothing is saved');
    SendPolicy(Restarted);
    Check(Policy.Judge(Watch, 'www.youtube.com', 'ads.example', RequestScript, Rule) = FirewallBlock,
      'site on: filtered again');
    Check(not Policy.IsTrusted(Watch), 'site on: scriptlets run again');
  finally
    Policy.Free;
    Restarted.Free;
    Browser.Free;
  end;
end;

procedure TestCommitAndRevert;
var
  Permanent, Session: TRuleSet;
begin
  Permanent := TRuleSet.Create;
  Session := TRuleSet.Create;
  try
    Permanent.SetText('* * 3p-script block'#10'no-popups: other.org true'#10);
    Session.Assign(Permanent);
    Check(Session.ToText = Permanent.ToText, 'the temporary rules start as the permanent ones');
    Session.AddLine('example.com * 3p-script allow');
    Session.AddLine('example.com ads.net * block');
    Session.AddLine('no-cosmetic-filtering: example.com true');
    Session.AddLine('another.com * 3p block');
    Check(not Session.SameSiteAs(Permanent, 'example.com', ['ads.net']), 'the site has temporary changes');
    Check(Permanent.CopySiteFrom(Session, 'example.com', ['ads.net']), 'committing the site');
    Check(Session.SameSiteAs(Permanent, 'example.com', ['ads.net']), 'is saved');
    Check(Pos('another.com', Permanent.ToText) = 0, 'other sites'' temporary rules are not committed');
    Session.AddLine('example.com * 3p block');
    Check(Session.CopySiteFrom(Permanent, 'example.com', ['ads.net']), 'reverting the site');
    Check(Pos('example.com * 3p block', Session.ToText) = 0, 'drops its temporary rule');
    Check(Pos('another.com * 3p block', Session.ToText) > 0, 'and keeps other sites''');
    Check(Pos('no-cosmetic-filtering: example.com true', Permanent.ToText) > 0, 'switches are committed too');
  finally
    Permanent.Free;
    Session.Free;
  end;
end;

procedure RunDynamicTests;
begin
  TestHostnameParts;
  TestRuleParser;
  TestRulePrecedence;
  TestSwitches;
  TestTrustedSites;
  TestPolicy;
  TestSiteTurnedOff;
  TestCommitAndRevert;
end;

end.
