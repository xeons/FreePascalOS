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
  rfkill: the radio switches (Linux's rfkill(8)).

    rfkill [list]                 each radio: its index, type, name, and
                                  whether it is soft or hard blocked
    rfkill block TYPE|INDEX       soft block a type (all, wlan or wifi,
                                  bluetooth, ...) or one radio
    rfkill unblock TYPE|INDEX     unblock it again
}
program rfkill;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.RadioSwitches;

function YesNo(Value: Boolean): string;
begin
  if Value then
    Result := 'yes'
  else
    Result := 'no';
end;

procedure List;
var
  Switches: TRadioSwitchArray;
  Index: Integer;
begin
  Switches := ListRadioSwitches;
  if Length(Switches) = 0 then
  begin
    WriteLn('no radio switches');
    Exit;
  end;
  WriteLn(Format('%-3s %-10s %-8s %-8s %s', ['ID', 'TYPE', 'DEVICE', 'SOFT', 'HARD']));
  for Index := 0 to High(Switches) do
    WriteLn(Format('%-3d %-10s %-8s %-8s %s', [Switches[Index].Index, Switches[Index].TypeName,
      Switches[Index].Name, YesNo(Switches[Index].SoftBlocked), YesNo(Switches[Index].HardBlocked)]));
end;

function Block(const Target: string; Blocked: Boolean): Integer;
var
  Switches: TRadioSwitchArray;
  Index, Number: Integer;
  Error: LongInt;
begin
  Error := ErrorNotFound;
  if TryStrToInt(Target, Number) then
  begin
    Switches := ListRadioSwitches;
    for Index := 0 to High(Switches) do
      if Switches[Index].Index = Number then
        Error := BlockRadioSwitch(Switches[Index].Id, Blocked);
  end
  else
    Error := BlockRadioType(Target, Blocked);
  if Error <> ErrorNone then
  begin
    WriteLn(StdErr, 'rfkill: ', Target, ': ', ErrorMessage(Error));
    Exit(1);
  end;
  Result := 0;
end;

begin
  if (ParamCount = 0) or (ParamStr(1) = 'list') then
    List
  else if (ParamStr(1) = 'block') and (ParamCount = 2) then
    Halt(Block(ParamStr(2), True))
  else if (ParamStr(1) = 'unblock') and (ParamCount = 2) then
    Halt(Block(ParamStr(2), False))
  else
  begin
    WriteLn(StdErr, 'usage: rfkill [list] | block TYPE|INDEX | unblock TYPE|INDEX');
    Halt(2);
  end;
end.
