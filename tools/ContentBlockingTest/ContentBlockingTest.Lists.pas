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
  Filter list management: the catalogue, the update schedule ("!
  Expires:", uBO's defaults, oldest first), the lists' saved state, the
  user image compiled from lists and My filters, the logger's list
  lookup, backups, the picker's candidates and the event stream.
}
unit ContentBlockingTest.Lists;

{$mode objfpc}
{$H+}

interface

procedure RunListTests;

implementation

uses
  SysUtils,
  TestChecks,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.Images,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.ListCatalogue,
  ContentBlocking.ListSchedule,
  ContentBlocking.UserImages,
  ContentBlocking.FilterOrigins,
  ContentBlocking.Backups,
  ContentBlocking.PickerFilters,
  ContentBlocking.Events;

const
  CatalogueText =
    '# a comment'#10 +
    'one | Ads | yes | yes | GPL-3.0 | List One | https://lists.example/one.txt | 4'#10 +
    'two | Privacy | no | yes | CC0-1.0 | List Two | https://lists.example/two.txt | 1'#10 +
    'three | Ads | yes | no | Terms | List Three | https://lists.example/three.txt | 0'#10 +
    'broken | line'#10;
  Day = 24 * 3600;

procedure TestCatalogue;
var
  Catalogue: TFilterListCatalogue;
  Groups: TStringArray;
begin
  Catalogue := TFilterListCatalogue.Create;
  try
    Catalogue.LoadText(CatalogueText);
    Check(Catalogue.Count = 3, 'the catalogue has its three lists');
    Check(Catalogue.Entry(0).OnByDefault and Catalogue.Entry(0).Bundled and (Catalogue.Entry(0).UpdateDays = 4),
      'fields are read');
    Check(not Catalogue.Entry(2).Bundled and (Catalogue.Entry(2).UpdateDays = DefaultUpdateDays),
      'no update days: uBO''s default');
    Groups := Catalogue.Groups;
    Check((Length(Groups) = 2) and (Groups[0] = 'Ads') and (Groups[1] = 'Privacy'), 'groups in order');
    Check(Catalogue.AddCustom('https://my.lists/extra.txt', ''), 'a custom list is added');
    Check(not Catalogue.AddCustom('https://my.lists/extra.txt', ''), 'only once');
    Check(not Catalogue.AddCustom('ftp://my.lists/x', ''), 'only http and https');
    Check(Catalogue.Entry(3).Custom and (Catalogue.Entry(3).Group = CustomListGroup), 'custom lists are grouped');
    Catalogue.RemoveCustom('https://my.lists/extra.txt');
    Check(Catalogue.Count = 3, 'and removed');
    Catalogue.RemoveCustom('one');
    Check(Catalogue.Count = 3, 'catalogue lists cannot be removed');
  finally
    Catalogue.Free;
  end;
end;

procedure TestExpires;
var
  Hours: LongInt;
begin
  Check(ParseExpiresHours('4 days (update frequency)', Hours) and (Hours = 96), '"4 days" is 96 hours');
  Check(ParseExpiresHours('12 hours', Hours) and (Hours = 12), '"12 hours"');
  Check(ParseExpiresHours('1h', Hours) and (Hours = 4), 'hours are at least 4');
  Check(ParseExpiresHours('30m', Hours) and (Hours = 4), 'minutes are at least 240');
  Check(ParseExpiresHours('300 m', Hours) and (Hours = 5), '300 minutes');
  Check(ParseExpiresHours('2 w', Hours) and (Hours = 336), 'weeks');
  Check(not ParseExpiresHours('0 days', Hours), 'zero is no expiry');
  Check(not ParseExpiresHours('soon', Hours), 'no number is no expiry');
  Check(ListHeaderField('[Adblock Plus 2.0]'#10'! Title: My List'#10'! Expires: 2 days'#10'||a.com^'#10,
    'Expires') = '2 days', 'the Expires header is found');
  Check(ListHeaderField('# Title: Hosts'#10'0.0.0.0 a.com'#10, 'Title') = 'Hosts', 'a "# " header too');
  Check(ListHeaderField('! Last-Modified: today'#10, 'Last modified') = 'today', 'hyphens and spaces alike');
  Check(ListHeaderField('! Expires: %expires%'#10, 'Expires') = '', 'placeholders are left out');
  Check(ListHeaderField(StringOfChar('x', 1100) + #10'! Expires: 1 day', 'Expires') = '',
    'only the first 1024 bytes are read');
end;

procedure TestSchedule;
var
  Catalogue: TFilterListCatalogue;
  States, Loaded: TListStates;
  State: TListState;
  Due: TStringArray;
  Now: Int64;
begin
  Now := 1000 * Day;
  Catalogue := TFilterListCatalogue.Create;
  States := TListStates.Create;
  Loaded := TListStates.Create;
  try
    Catalogue.LoadText(CatalogueText);
    States.AddDefaults(Catalogue);
    Check(States.IsEnabled('one') and not States.IsEnabled('two') and States.IsEnabled('three'),
      'new profiles get the default lists');
    Due := DueLists(Catalogue, States, Now, False);
    Check(Length(Due) = 2, 'lists never downloaded are due');

    State := States.Find('one');
    NoteDownloaded(State, '! Title: One'#10'! Expires: 1 day'#10, Now - 2 * Day);
    States.Store(State);
    State := States.Find('three');
    NoteDownloaded(State, '||a.com^'#10, Now - 2 * Day);
    States.Store(State);
    Check(States.Find('one').ExpiresHours = 24, 'the list''s Expires is kept');
    Check(States.Find('one').Title = 'One', 'and its title');
    Check(not IsUpdateDue(States.Find('three'), 7, Now), 'without Expires the catalogue''s days count');
    Check(IsUpdateDue(States.Find('one'), 4, Now), 'Expires wins over the catalogue');
    Due := DueLists(Catalogue, States, Now, False);
    Check((Length(Due) = 1) and (Due[0] = 'one'), 'only the expired list is due');
    Due := DueLists(Catalogue, States, Now, True);
    Check(Length(Due) = 2, '"update now" takes every list that is on');

    State := States.Find('three');
    State.WriteTime := Now - 9 * Day;
    States.Store(State);
    Due := DueLists(Catalogue, States, Now, False);
    Check((Length(Due) = 2) and (Due[0] = 'three'), 'the most obsolete list goes first');
    Check(NextDueTime(Catalogue, States, Now) = Now, 'something is due now');
    State := States.Find('one');
    State.WriteTime := Now;
    States.Store(State);
    State := States.Find('three');
    State.WriteTime := Now;
    States.Store(State);
    Check(NextDueTime(Catalogue, States, Now) = Now + Day, 'the next is the list expiring first');
    States.SetEnabled('two', True);
    State := States.Find('two');
    State.LastError := 'HTTP 404 | not found';
    States.Store(State);

    Loaded.LoadText(States.ToText);
    Check(Loaded.Count = 3, 'list states are saved and read back');
    Check(Loaded.IsEnabled('two') and (Loaded.Find('one').ExpiresHours = 24) and
      (Loaded.Find('one').WriteTime = Now), 'with their fields');
    Check(Pos('HTTP 404', Loaded.Find('two').LastError) = 1, 'errors survive with their bars replaced');
  finally
    Catalogue.Free;
    States.Free;
    Loaded.Free;
  end;
end;

function Blocks(Image: TFilterImage; const Url, DocumentUrl: string; Kind: TRequestType): Boolean;
var
  Matcher: TNetworkMatcher;
  Details: TRequestDetails;
begin
  Matcher := TNetworkMatcher.Create(Image);
  try
    Details := Default(TRequestDetails);
    Details.Prepare(Url, DocumentUrl, Kind, 'GET');
    Result := Matcher.MatchRequest(Details) = MatchBlock;
  finally
    Matcher.Free;
  end;
end;

procedure TestUserImage;
var
  Sources: TUserListSources;
  Compiled: TUserImageResult;
  Image: TFilterImage;
  First, Second: string;
begin
  Sources := nil;
  SetLength(Sources, 2);
  Sources[0].Id := 'ublock-filters';
  Sources[0].Text := '||ads.example^'#10'##.banner'#10;
  Sources[1].Id := 'plowe-0';
  Sources[1].Text := '127.0.0.1 tracker.example'#10;
  Sources[1].WriteTime := 5;
  Compiled := CompileUserImage(Sources, '||mine.example^'#10'@@||ads.example/ok^'#10, False);
  Check(Compiled.Lists = 3, 'two lists and My filters are compiled');
  Image := TFilterImage.FromBytes(Compiled.Bytes);
  Check(Image <> nil, 'the user image reads back');
  if Image <> nil then
  begin
    Check(Blocks(Image, 'https://ads.example/x.js', 'https://site.example/', RequestScript), 'a list''s filter applies');
    Check(Blocks(Image, 'https://tracker.example/p', 'https://site.example/', RequestImage), 'a hosts file applies');
    Check(Blocks(Image, 'https://mine.example/a', 'https://site.example/', RequestScript), 'My filters apply');
    Check(not Blocks(Image, 'https://ads.example/ok', 'https://site.example/', RequestScript),
      'My filters'' exceptions apply over the lists');
    Image.Free;
  end;
  First := UserImageSignature(Sources, 'a', False);
  Sources[1].WriteTime := 6;
  Second := UserImageSignature(Sources, 'a', False);
  Check(First <> Second, 'a newer download changes the signature');
  Check(UserImageSignature(Sources, 'a', False) <> UserImageSignature(Sources, 'b', False),
    'so do My filters');
  Check(IsTrustedListId('ublock-badware') and not IsTrustedListId('easylist'), 'uBO''s lists are trusted');
end;

procedure TestFilterOrigins;
var
  Index: TFilterOriginIndex;
begin
  Index := TFilterOriginIndex.Create;
  try
    Index.AddList('easylist', '! comment'#10'||ads.example^'#10'##.banner'#13#10);
    Index.AddList('user-filters', '||mine.example^'#10'||ads.example^'#10);
    Check(Index.ListOf('||ads.example^') = 'easylist', 'a filter''s list is the first that has it');
    Check(Index.ListOf('##.banner') = 'easylist', 'carriage returns are trimmed');
    Check(Index.ListOf('||mine.example^') = 'user-filters', 'My filters are a list too');
    Check(Index.ListOf('! comment') = '', 'comments are not filed');
    Check(Index.ListOf('||nowhere^') = '', 'unknown filters have no list');
  finally
    Index.Free;
  end;
end;

procedure TestBackup;
var
  Backup, Restored: TBlockerBackup;
begin
  Backup := Default(TBlockerBackup);
  Backup.Settings := TStringArray.Create('badge: on', 'large-media-size: 80');
  Backup.EnabledLists := TStringArray.Create('easylist', 'plowe-0');
  Backup.CustomLists := TStringArray.Create('https://my.lists/x.txt');
  Backup.MyFilters := '||ads.example^'#10'[Adblock Plus 2.0]'#10'\odd'#10;
  Backup.MyRules := '* * 3p-script block'#10;
  Backup.TrustedSites := 'example.com'#10;
  Check(DecodeBackup(EncodeBackup(Backup), Restored), 'a backup reads back');
  Check((Length(Restored.EnabledLists) = 2) and (Restored.EnabledLists[1] = 'plowe-0'), 'its lists');
  Check((Length(Restored.CustomLists) = 1), 'its custom lists');
  Check(Restored.MyFilters = Backup.MyFilters, 'My filters as written, lines like sections too');
  Check(Restored.MyRules = Backup.MyRules, 'its rules');
  Check(Restored.TrustedSites = Backup.TrustedSites, 'its trusted sites');
  Check(SettingValue(Restored.Settings, 'large-media-size', '50') = '80', 'its settings');
  Check(SettingValue(Restored.Settings, 'missing', 'x') = 'x', 'missing settings take the default');
  Check(not DecodeBackup('just text', Restored), 'other files are refused');
end;

procedure TestPicker;
var
  Path, Decoded: TPickedPath;
  Candidates: TStringArray;
begin
  Path := nil;
  SetLength(Path, 3);
  Path[0].TagName := 'IMG';
  SetLength(Path[0].Attributes, 1);
  Path[0].Attributes[0].Name := 'src';
  Path[0].Attributes[0].Value := 'https://cdn.ads.example/b/1.png';
  Path[1].TagName := 'div';
  Path[1].Classes := TStringArray.Create('ad', 'box');
  Path[2].TagName := 'section';
  Path[2].Id := '2col';
  Candidates := CosmeticCandidates(Path);
  Check((Length(Candidates) = 3) and (Candidates[0] = 'img[src="https://cdn.ads.example/b/1.png"]'),
    'an element without id or class is named by its address');
  Check(Candidates[1] = '.ad.box > img[src="https://cdn.ads.example/b/1.png"]', 'its parent joins it');
  Check(Copy(Candidates[2], 1, 9) = '#\32 col ', 'an id starting with a digit is escaped');
  Candidates := CosmeticCandidates(Copy(Path, 1, 2));
  Check((Candidates[0] = '.ad.box') and (Candidates[1] = 'div.ad.box'), 'classes, then with the tag');
  Candidates := NetworkCandidates('https://cdn.ads.example/b/c/1.png?x=1#f');
  Check((Length(Candidates) = 5) and (Candidates[0] = '||cdn.ads.example/b/c/1.png?x=1') and
    (Candidates[1] = '||cdn.ads.example/b/c/1.png') and (Candidates[2] = '||cdn.ads.example/b/c/') and
    (Candidates[3] = '||cdn.ads.example/b/') and (Candidates[4] = '||cdn.ads.example^'),
    'network candidates go from the address to the host');
  Check(CosmeticFilterFor('www.example.com', '.ad', False) = 'www.example.com##.ad', 'a specific filter');
  Check(CosmeticFilterFor('www.example.com', '.ad', True) = '##.ad', 'a generic filter');
  Decoded := DecodePickedPath(EncodePickedPath(Path));
  Check((Length(Decoded) = 3) and (Decoded[0].Attributes[0].Value = Path[0].Attributes[0].Value) and
    (Length(Decoded[1].Classes) = 2) and (Decoded[2].Id = '2col'), 'a picked path travels as text');
end;

procedure TestEvents;
var
  Events, Decoded: TBlockingEvents;
begin
  Events := nil;
  SetLength(Events, 2);
  Events[0].Kind := EventRequest;
  Events[0].Outcome := OutcomeBlocked;
  Events[0].Source := SourceStaticFilter;
  Events[0].RequestType := RequestScript;
  Events[0].ThirdParty := True;
  Events[0].Url := 'https://ads.example/a.js?x'#9'y';
  Events[0].Filter := '||ads.example^';
  Events[0].Time := 12345;
  Events[1].Kind := EventCosmetic;
  Events[1].Outcome := OutcomeApplied;
  Events[1].Filter := 'example.com##.ad\x';
  Decoded := DecodeEvents(EncodeEvents(Events));
  Check(Length(Decoded) = 2, 'events travel as text');
  Check((Decoded[0].Url = Events[0].Url) and Decoded[0].ThirdParty and (Decoded[0].RequestType = RequestScript) and
    (Decoded[0].Time = 12345) and (Decoded[0].Outcome = OutcomeBlocked), 'with every field, tabs escaped');
  Check(Decoded[1].Filter = Events[1].Filter, 'backslashes survive');
end;

procedure RunListTests;
begin
  TestCatalogue;
  TestExpires;
  TestSchedule;
  TestUserImage;
  TestFilterOrigins;
  TestBackup;
  TestPicker;
  TestEvents;
end;

end.
