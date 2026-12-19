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
  Programs the desktop starts when it starts (the user's over the
  system's):

    Desktop/StartupPrograms = ["/bin/liveinstaller", "notepad /home/user/todo.txt"]

  Each entry is a command and its arguments, separated by spaces; a
  command without a '/' is found as the Start menu finds programs. The
  installer image's live system starts its installer this way. Each
  start is said ("startup /bin/liveinstaller"); one that cannot start is
  said in a message box, as any other.
}
unit Desktop.StartupPrograms;

{$mode objfpc}
{$H+}

interface

const
  StartupProgramsSetting = 'Desktop/StartupPrograms';

procedure StartStartupPrograms;

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations,
  Desktop.Programs,
  Desktop.Report;

procedure StartStartupPrograms;
var
  Store: TSettings;
  Entries: TStringArray;
  Words: TStringArray;
  Arguments: array of string;
  Index: Integer;
  WordIndex: Integer;
begin
  Store := OpenSettings;
  try
    Entries := Store.ReadList(StartupProgramsSetting, nil);
  finally
    Store.Free;
  end;
  for Index := 0 to High(Entries) do
  begin
    Words := Trim(Entries[Index]).Split([' '], TStringSplitOptions.ExcludeEmpty);
    if Length(Words) = 0 then
      Continue;
    Arguments := nil;
    SetLength(Arguments, Length(Words) - 1);
    for WordIndex := 1 to High(Words) do
      Arguments[WordIndex - 1] := Words[WordIndex];
    Say('startup ' + Trim(Entries[Index]));
    StartCommandWith(Words[0], Arguments, ExtractFileName(Words[0]));
  end;
end;

end.
