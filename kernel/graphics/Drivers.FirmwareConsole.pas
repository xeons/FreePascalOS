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
  What the display drivers know of the firmware's console: its
  framebuffer, and whether Drivers.Displays is in its console step (a
  driver started then takes the console over; Bochs's when its BAR
  holds the framebuffer, Intel's always) or past it.
}
unit Drivers.FirmwareConsole;

{$mode objfpc}

interface

uses
  Boot.Information;

procedure SetFirmwareFramebuffer(const Framebuffer: TFramebufferInformation);
function FirmwareFramebuffer: TFramebufferInformation;

procedure OpenConsoleTakeover;
procedure CloseConsoleTakeover;
function ConsoleTakeoverIsOpen: Boolean;
{ A driver started in the console step says it took the console. }
procedure MarkConsoleTaken;
function ConsoleIsTaken: Boolean;

implementation

var
  Saved: TFramebufferInformation;
  TakeoverOpen: Boolean;
  Taken: Boolean;

procedure SetFirmwareFramebuffer(const Framebuffer: TFramebufferInformation);
begin
  Saved := Framebuffer;
end;

function FirmwareFramebuffer: TFramebufferInformation;
begin
  Result := Saved;
end;

procedure OpenConsoleTakeover;
begin
  TakeoverOpen := True;
end;

procedure CloseConsoleTakeover;
begin
  TakeoverOpen := False;
end;

function ConsoleTakeoverIsOpen: Boolean;
begin
  Result := TakeoverOpen;
end;

procedure MarkConsoleTaken;
begin
  Taken := True;
end;

function ConsoleIsTaken: Boolean;
begin
  Result := Taken;
end;

end.
