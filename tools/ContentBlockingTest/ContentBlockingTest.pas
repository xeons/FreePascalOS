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
  Checks libcontentblocking on the host: the network filter parser and
  matcher (uBO's own cases), cosmetic, procedural and scriptlet filters,
  and, when uBO's test data has been downloaded, the 249134 requests of
  its request data test with timings.

    ContentBlockingTest [UBO-DATA-DIRECTORY]

  The directory defaults to ~/Downloads/sources/ublock-origin.
}
program ContentBlockingTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  TestChecks,
  ContentBlockingTest.Engine,
  ContentBlockingTest.Network,
  ContentBlockingTest.Cosmetic,
  ContentBlockingTest.Dynamic,
  ContentBlockingTest.Lists,
  ContentBlockingTest.Includes,
  ContentBlockingTest.XPath,
  ContentBlockingTest.Modifiers,
  ContentBlockingTest.Procedural,
  ContentBlockingTest.Scriptlets,
  ContentBlockingTest.RequestData;

var
  DataDirectory: string;

begin
  if ParamCount >= 1 then
    DataDirectory := ParamStr(1)
  else
    DataDirectory := GetEnvironmentVariable('HOME') + '/Downloads/sources/ublock-origin';
  RunNetworkTests;
  RunCosmeticTests;
  RunDynamicTests;
  RunListTests;
  RunIncludeTests;
  RunXPathTests;
  RunProceduralTests;
  RunScriptletTests(IncludeTrailingPathDelimiter(DataDirectory) + 'uBlock');
  RunModifierTests(IncludeTrailingPathDelimiter(DataDirectory) + 'uBlock');
  RunRequestDataTest(DataDirectory);
  FinishChecks('CONTENT BLOCKING TEST');
end.
