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
  The suites other people wrote, when they have been downloaded (they
  are not part of the tree; the test says so and goes on without them):

  - nst/JSONTestSuite's test_parsing: every y_ file must be accepted
    and every n_ file refused, both whole and pushed a byte at a time;
    what the i_ files (implementation-defined) get is listed;
  - json-patch/json-patch-tests: tests.json and spec_tests.json, each
    case's patch applied and its result or its error checked.
}
unit JsonTest.Suites;

{$mode objfpc}
{$H+}

interface

procedure RunParsingSuite(const Folder: string);
procedure RunPatchSuite(const Folder: string);

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Json.Errors,
  Json.Options,
  Json.Values,
  Json.Parsing,
  Json.PushParser,
  Json.Patch;

function ReadFileText(const Name: string): string;
var
  Input: TFileStream;
begin
  Input := TFileStream.Create(Name, fmOpenRead or fmShareDenyNone);
  try
    Result := '';
    SetLength(Result, Input.Size);
    if Input.Size > 0 then
      Input.ReadBuffer(Result[1], Input.Size);
  finally
    Input.Free;
  end;
end;

{ Whether the push parser, fed a byte at a time, takes Text. }
function PushAccepts(const Text: string): Boolean;
var
  Parser: TJsonPushParser;
  Position: Integer;
begin
  Parser := TJsonPushParser.Create;
  try
    try
      for Position := 1 to Length(Text) do
        Parser.Feed(@Text[Position], 1);
      Parser.Finish;
      Result := Parser.DocumentCount = 1;
    except
      on EJsonParseError do
        Result := False;
    end;
  finally
    Parser.Free;
  end;
end;

procedure RunParsingSuite(const Folder: string);
var
  Search: TSearchRec;
  Names: TStringList;
  Index, YesAccepted, YesTotal, NoRefused, NoTotal, ImplementationAccepted, ImplementationTotal, Mismatches, Crashes: Integer;
  Name, Text: string;
  Accepted: Boolean;
  Verdicts: string;
begin
  if not DirectoryExists(Folder) then
  begin
    WriteLn('info JSONTestSuite not found in ', Folder, ': skipped');
    Exit;
  end;
  Names := TStringList.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*.json', faAnyFile, Search) = 0 then
    begin
      repeat
        Names.Add(Search.Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    Names.Sort;
    YesAccepted := 0;
    YesTotal := 0;
    NoRefused := 0;
    NoTotal := 0;
    ImplementationAccepted := 0;
    ImplementationTotal := 0;
    Mismatches := 0;
    Crashes := 0;
    for Index := 0 to Names.Count - 1 do
    begin
      Name := Names[Index];
      Text := ReadFileText(IncludeTrailingPathDelimiter(Folder) + Name);
      try
        Accepted := IsValidJson(Text);
        if PushAccepts(Text) <> Accepted then
        begin
          WriteLn('     whole and pushed disagree on ', Name);
          Inc(Mismatches);
        end;
      except
        on Error: Exception do
        begin
          WriteLn('     ', Name, ': ', Error.ClassName, ': ', Error.Message);
          Inc(Crashes);
          Continue;
        end;
      end;
      case Name[1] of
        'y':
          begin
            Inc(YesTotal);
            if Accepted then
              Inc(YesAccepted)
            else
              WriteLn('     refused ', Name);
          end;
        'n':
          begin
            Inc(NoTotal);
            if not Accepted then
              Inc(NoRefused)
            else
              WriteLn('     accepted ', Name);
          end;
        'i':
          begin
            Inc(ImplementationTotal);
            if Accepted then
            begin
              Inc(ImplementationAccepted);
              Verdicts := 'accepted';
            end
            else
              Verdicts := 'refused';
            WriteLn('info JSONTestSuite ', Name, ': ', Verdicts);
          end;
      end;
    end;
    Check((YesTotal > 0) and (YesAccepted = YesTotal), Format('JSONTestSuite: %d of %d y_ files accepted', [YesAccepted, YesTotal]));
    Check((NoTotal > 0) and (NoRefused = NoTotal), Format('JSONTestSuite: %d of %d n_ files refused', [NoRefused, NoTotal]));
    Check(Mismatches = 0, 'JSONTestSuite: the push parser agrees on every file');
    Check(Crashes = 0, 'JSONTestSuite: nothing but parse errors raised');
    WriteLn(Format('info JSONTestSuite: y_ %d/%d accepted, n_ %d/%d refused, i_ %d accepted and %d refused',
      [YesAccepted, YesTotal, NoRefused, NoTotal, ImplementationAccepted, ImplementationTotal - ImplementationAccepted]));
  finally
    Names.Free;
  end;
end;

procedure RunPatchFile(const FileName: string; var Passed, Failed, Skipped: Integer);
var
  Cases: TJsonValue;
  Index: Integer;
  Item: TJsonObject;
  Result: TJsonValue;
  Title: string;
  Good: Boolean;
begin
  Cases := ParseJson(ReadFileText(FileName));
  try
    for Index := 0 to TJsonArray(Cases).Count - 1 do
    begin
      Item := TJsonArray(Cases)[Index].AsObject;
      Title := Item.GetString('comment', '#' + IntToStr(Index));
      if Item.GetBoolean('disabled') or (Item.Values['doc'] = nil) or (Item.Values['patch'] = nil) then
      begin
        Inc(Skipped);
        Continue;
      end;
      Result := nil;
      try
        try
          Result := ApplyJsonPatch(Item.Values['doc'], Item.Values['patch']);
          if Item.Values['error'] <> nil then
            Good := False
          else if Item.Values['expected'] <> nil then
            Good := Result.SameValueAs(Item.Values['expected'])
          else
            Good := True;
        except
          on EJsonPatchError do
            Good := Item.Values['error'] <> nil;
        end;
      finally
        Result.Free;
      end;
      if Good then
        Inc(Passed)
      else
      begin
        Inc(Failed);
        WriteLn('     ', ExtractFileName(FileName), ': failed: ', Title);
      end;
    end;
  finally
    Cases.Free;
  end;
end;

procedure RunPatchSuite(const Folder: string);
var
  Passed, Failed, Skipped: Integer;
  Found: Boolean;
begin
  Passed := 0;
  Failed := 0;
  Skipped := 0;
  Found := False;
  if FileExists(IncludeTrailingPathDelimiter(Folder) + 'tests.json') then
  begin
    RunPatchFile(IncludeTrailingPathDelimiter(Folder) + 'tests.json', Passed, Failed, Skipped);
    Found := True;
  end;
  if FileExists(IncludeTrailingPathDelimiter(Folder) + 'spec_tests.json') then
  begin
    RunPatchFile(IncludeTrailingPathDelimiter(Folder) + 'spec_tests.json', Passed, Failed, Skipped);
    Found := True;
  end;
  if not Found then
  begin
    WriteLn('info json-patch-tests not found in ', Folder, ': skipped');
    Exit;
  end;
  Check((Passed > 0) and (Failed = 0), Format('json-patch-tests: %d passed, %d failed', [Passed, Failed]));
  WriteLn(Format('info json-patch-tests: %d passed, %d failed, %d disabled', [Passed, Failed, Skipped]));
end;

end.
