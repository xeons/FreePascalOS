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
  appearance - the machine's theme and accent colour

  appearance             the theme and the accent the system's settings
                         name (Appearance/Theme, Appearance/Accent)
  appearance -t THEME    makes THEME the theme (contour, contour-dark,
                         sunrise, classic)
  appearance -a ACCENT   makes ACCENT the accent: a preset's name
                         (blue, violet, amber, ...) or a colour (#rrggbb)

  Changed through the system settings service, which anyone may ask for
  these two (as the Control Panel's Appearance page does); the display
  server and every window program follow at once.
}
program appearance;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.SystemSettings,
  Sys.Streams,
  Configuration.Settings,
  Configuration.Locations,
  Util.CommandLine,
  Util.Messages,
  Util.SystemRequests;

const
  Usage = 'Usage: appearance [-t THEME] [-a ACCENT]'#10 +
    'Show the theme and accent colour, or change them (THEME: contour, contour-dark, sunrise, classic;'#10 +
    'ACCENT: a preset''s name such as blue, violet or amber, or #rrggbb).'#10;
  OptionTheme = 1;
  OptionAccent = 2;

procedure Change(Code: LongWord; const Value, What: string);
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(Code);
  SetRequestText(Request.Text, Value);
  Error := SendSystemRequest(Request, False);
  if Error <> ErrorNone then
    FailWithError(1, Error, Format('cannot set the %s to ''%s''', [What, Value]));
end;

procedure Show;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  try
    PrintStringLine('theme ' + Store.ReadString('Appearance/Theme', ''));
    PrintStringLine('accent ' + Store.ReadString('Appearance/Accent', ''));
  finally
    Store.Free;
  end;
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Changed: Boolean;
begin
  Changed := False;
  CommandLine := TCommandLine.Create([CommandOption('t', 'theme', True, OptionTheme),
    CommandOption('a', 'accent', True, OptionAccent)], Usage);
  while CommandLine.NextOption(Code, Value) do
  begin
    if Code = OptionTheme then
      Change(SystemRequestSetTheme, Value, 'theme')
    else if Code = OptionAccent then
      Change(SystemRequestSetAccent, Value, 'accent');
    Changed := True;
  end;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[0]]));
  CommandLine.Free;
  if not Changed then
    Show;
end.
