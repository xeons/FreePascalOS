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
  The virtual desktops as the shell sees them: how many there are, the
  one shown and their names. The display server is the authority on
  which windows show (it keeps each window's desktop and switches);
  the shell asks it (Windowing.Shell: SetDesktopCount, RemoveDesktop,
  SwitchToDesktop) and follows what it says (EventShellDesktops). The
  number and the names are the user's (Taskbar/DesktopCount,
  Taskbar/DesktopNames), given to the server when the shell starts.

  It says "desktops CURRENT COUNT" after each change.
}
unit Desktop.VirtualDesktops;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Windowing.Protocol,
  Desktop.TaskbarOptions;

type
  TVirtualDesktopsEvent = procedure of object;

  TVirtualDesktops = class
  private
    FCount: LongInt;
    FCurrent: LongInt;
    FNames: TStringArray;
    FOnChange: TVirtualDesktopsEvent;
    procedure Keep;
  public
    { Asks the server for the user's number of desktops. }
    constructor Create(const Options: TTaskbarOptions);
    { Takes an EventShellDesktops. }
    procedure TakeChange(const Message: TWindowMessage);
    { The options changed elsewhere (the names, the number). }
    procedure TakeOptions(const Options: TTaskbarOptions);
    function Name(Index: LongInt): string;
    procedure Rename(Index: LongInt; const NewName: string);
    { A desktop more, at the end (Show: switched to). }
    procedure Add(Show: Boolean);
    procedure Remove(Index: LongInt);
    procedure Switch(Index: LongInt);
    { The next or the one before (Step 1 or -1), if there is one. }
    procedure SwitchBy(Step: LongInt);
    property Count: LongInt read FCount;
    property Current: LongInt read FCurrent;
    property OnChange: TVirtualDesktopsEvent read FOnChange write FOnChange;
  end;

implementation

uses
  Windowing.Shell,
  Desktop.TaskbarSettings,
  Desktop.Report;

constructor TVirtualDesktops.Create(const Options: TTaskbarOptions);
begin
  inherited Create;
  FCount := 1;
  FNames := Options.DesktopNames;
  SetDesktopCount(Options.DesktopCount);
end;

{ The number and the names, for the next time. }
procedure TVirtualDesktops.Keep;
var
  Options: TTaskbarOptions;
begin
  Options := ReadTaskbarOptions;
  Options.DesktopCount := FCount;
  Options.DesktopNames := FNames;
  WriteDesktopNames(Options);
end;

procedure TVirtualDesktops.TakeChange(const Message: TWindowMessage);
begin
  FCurrent := LongInt(Message.Code);
  FCount := Message.Value;
  Say(Format('desktops %d %d', [FCurrent, FCount]));
  if Assigned(FOnChange) then
    FOnChange();
end;

procedure TVirtualDesktops.TakeOptions(const Options: TTaskbarOptions);
begin
  FNames := Options.DesktopNames;
  if Options.DesktopCount <> FCount then
    SetDesktopCount(Options.DesktopCount)
  else if Assigned(FOnChange) then
    FOnChange();
end;

function TVirtualDesktops.Name(Index: LongInt): string;
var
  Options: TTaskbarOptions;
begin
  Options.DesktopNames := FNames;
  Result := DesktopName(Options, Index);
end;

procedure TVirtualDesktops.Rename(Index: LongInt; const NewName: string);
var
  Options: TTaskbarOptions;
begin
  Options.DesktopNames := FNames;
  SetDesktopName(Options, Index, NewName);
  FNames := Options.DesktopNames;
  Keep;
  if Assigned(FOnChange) then
    FOnChange();
end;

procedure TVirtualDesktops.Add(Show: Boolean);
begin
  if FCount >= MaximumDesktops then
    Exit;
  Say('desktop-add');
  SetDesktopCount(FCount + 1);
  if Show then
    SwitchToDesktop(FCount);
  Inc(FCount);
  Keep;
end;

procedure TVirtualDesktops.Remove(Index: LongInt);
var
  Options: TTaskbarOptions;
begin
  if (FCount <= 1) or (Index < 0) or (Index >= FCount) then
    Exit;
  Say('desktop-remove ' + IntToStr(Index));
  Options.DesktopNames := FNames;
  RemoveDesktopName(Options, Index);
  FNames := Options.DesktopNames;
  RemoveDesktop(Index);
  Dec(FCount);
  Keep;
end;

procedure TVirtualDesktops.Switch(Index: LongInt);
begin
  if (Index >= 0) and (Index < FCount) and (Index <> FCurrent) then
    SwitchToDesktop(Index);
end;

procedure TVirtualDesktops.SwitchBy(Step: LongInt);
begin
  Switch(FCurrent + Step);
end;

end.
