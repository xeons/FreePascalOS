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

{ Host stand-in for the kernel's debug output (BluetoothTest): the
  lines are kept (DebugLines) for the tests to look at, and shown with
  BLUETOOTH_TEST_DEBUG in the environment. }
unit Debug.Output;

{$mode objfpc}
{$H+}

interface

uses
  Classes;

var
  DebugLines: TStringList;

procedure DebugBeginMessage;
procedure DebugEndMessage;
procedure DebugWrite(Text: PChar);
procedure DebugWriteLine(Text: PChar);
procedure DebugWriteDecimal(Value: QWord);
procedure DebugWriteHex(Value: QWord; MinimumDigits: LongWord);
procedure DebugWriteTag(Component: PChar);

implementation

uses
  SysUtils;

var
  Line: string = '';
  Show: Boolean = False;

procedure DebugBeginMessage;
begin
end;

procedure DebugEndMessage;
begin
end;

procedure DebugWrite(Text: PChar);
begin
  Line := Line + StrPas(Text);
end;

procedure DebugWriteLine(Text: PChar);
begin
  Line := Line + StrPas(Text);
  DebugLines.Add(Line);
  if Show then
    WriteLn(Line);
  Line := '';
end;

procedure DebugWriteDecimal(Value: QWord);
begin
  Line := Line + IntToStr(Value);
end;

procedure DebugWriteHex(Value: QWord; MinimumDigits: LongWord);
begin
  Line := Line + IntToHex(Value, MinimumDigits);
end;

procedure DebugWriteTag(Component: PChar);
begin
  Line := Line + '[' + StrPas(Component) + '] ';
end;

initialization
  DebugLines := TStringList.Create;
  Show := GetEnvironmentVariable('BLUETOOTH_TEST_DEBUG') <> '';
finalization
  DebugLines.Free;
end.
