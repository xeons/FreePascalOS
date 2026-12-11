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
  The Start menu's context menus, built as TMenuItems whose items carry
  a TStartContextVerb in their Tag; the menu's window carries the verb
  out.

    a program        Open, Pin to Start menu / Unpin from Start menu,
                     Pin to taskbar / Unpin from taskbar, Remove from
                     this list (a frequent program), Properties
    a place          Open, Show on desktop (Computer, the home folder,
                     Network, Control Panel; checked while shown)
    a recent item    Open, Pin to this list / Unpin from this list,
                     Remove from this list

  (The system has no way to run a program as another user, so that verb
  is left out.)
}
unit Desktop.StartMenuContext;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Menus;

type
  TStartContextVerb = (VerbOpen, VerbPinStart, VerbUnpinStart, VerbPinTaskbar, VerbUnpinTaskbar, VerbRemove,
    VerbProperties, VerbShowOnDesktop, VerbPinItem, VerbUnpinItem, VerbForgetItem);

function ProgramContextMenu(Handler: TMenuItemEvent; PinnedToStart, PinnedToTaskbar, Removable: Boolean): TMenuItem;
function PlaceContextMenu(Handler: TMenuItemEvent; HasDesktopIcon, OnDesktop: Boolean): TMenuItem;
function RecentItemContextMenu(Handler: TMenuItemEvent; Pinned: Boolean): TMenuItem;
function VerbOf(Item: TMenuItem): TStartContextVerb;

implementation

function AddVerb(Menu: TMenuItem; const Caption: string; Verb: TStartContextVerb; Handler: TMenuItemEvent): TMenuItem;
begin
  Result := Menu.Add(Caption, Handler);
  Result.Tag := Ord(Verb);
end;

function ProgramContextMenu(Handler: TMenuItemEvent; PinnedToStart, PinnedToTaskbar, Removable: Boolean): TMenuItem;
begin
  Result := TMenuItem.Create('');
  AddVerb(Result, '&Open', VerbOpen, Handler).IsDefault := True;
  Result.AddSeparator;
  if PinnedToStart then
    AddVerb(Result, 'Unpin from Start men&u', VerbUnpinStart, Handler)
  else
    AddVerb(Result, 'Pin to Start men&u', VerbPinStart, Handler);
  if PinnedToTaskbar then
    AddVerb(Result, 'Unpin from tas&kbar', VerbUnpinTaskbar, Handler)
  else
    AddVerb(Result, 'Pin to tas&kbar', VerbPinTaskbar, Handler);
  if Removable then
    AddVerb(Result, 'Remove from this &list', VerbRemove, Handler);
  Result.AddSeparator;
  AddVerb(Result, 'P&roperties', VerbProperties, Handler);
end;

function PlaceContextMenu(Handler: TMenuItemEvent; HasDesktopIcon, OnDesktop: Boolean): TMenuItem;
begin
  Result := TMenuItem.Create('');
  AddVerb(Result, '&Open', VerbOpen, Handler).IsDefault := True;
  if HasDesktopIcon then
  begin
    Result.AddSeparator;
    AddVerb(Result, '&Show on desktop', VerbShowOnDesktop, Handler).Checked := OnDesktop;
  end;
end;

function RecentItemContextMenu(Handler: TMenuItemEvent; Pinned: Boolean): TMenuItem;
begin
  Result := TMenuItem.Create('');
  AddVerb(Result, '&Open', VerbOpen, Handler).IsDefault := True;
  Result.AddSeparator;
  if Pinned then
    AddVerb(Result, 'Unpin from this l&ist', VerbUnpinItem, Handler)
  else
    AddVerb(Result, 'Pin to this l&ist', VerbPinItem, Handler);
  AddVerb(Result, 'Remove from this &list', VerbForgetItem, Handler);
end;

function VerbOf(Item: TMenuItem): TStartContextVerb;
begin
  if (Item.Tag >= Ord(Low(TStartContextVerb))) and (Item.Tag <= Ord(High(TStartContextVerb))) then
    Result := TStartContextVerb(Item.Tag)
  else
    Result := VerbOpen;
end;

end.
