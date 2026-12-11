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
  The Start menu, as the taskbar sees it: opened from the Start button
  (or the Super key, Ctrl+Esc), in the style the options say - the
  two-column menu (Desktop.StartMenuWindow) or the classic cascading
  one (Desktop.ClassicStartMenu) - next to the taskbar, lined up with
  the button. What the menu asks of the taskbar (its pins, the network
  flyout, the Run dialog, the properties) comes back by events.
}
unit Desktop.StartMenu;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Controls.Base,
  Controls.Window,
  Desktop.ClassicStartMenu,
  Desktop.StartMenuWindow;

type
  TStartMenu = class
  private
    FWindow: TStartMenuWindow;
    FClassic: TClassicStartMenu;
    FOpen: Boolean;
    FOnClosed: TControlEvent;
    FOnRequest: TStartMenuRequestEvent;
    FIsPinned: TProgramPinnedQuery;
    FOnPinChanged: TProgramPinChange;
    procedure MenuClosed(Sender: TControl);
    procedure Requested(Request: TStartMenuRequest);
    function TaskbarPinned(const ProgramName: string): Boolean;
    procedure TaskbarPinChanged(const ProgramName: string; Pinned: Boolean);
  public
    constructor Create;
    destructor Destroy; override;
    { Opens it for Owner (the taskbar) from Anchor (the Start button,
      screen logical units). }
    procedure Open(Owner: TControlWindow; const Anchor: TRectangle);
    procedure Close;
    property IsOpen: Boolean read FOpen;
    property OnClosed: TControlEvent read FOnClosed write FOnClosed;
    property OnRequest: TStartMenuRequestEvent read FOnRequest write FOnRequest;
    property IsPinned: TProgramPinnedQuery read FIsPinned write FIsPinned;
    property OnPinChanged: TProgramPinChange read FOnPinChanged write FOnPinChanged;
  end;

implementation

uses
  SysUtils,
  Windowing.Displays,
  Desktop.TaskbarOptions,
  Desktop.TaskbarPlace,
  Desktop.StartMenuOptions,
  Desktop.StartMenuSettings;

constructor TStartMenu.Create;
begin
  inherited Create;
end;

destructor TStartMenu.Destroy;
begin
  FClassic.Free;
  FWindow.Free;
  inherited Destroy;
end;

procedure TStartMenu.Open(Owner: TControlWindow; const Anchor: TRectangle);
var
  Width: LongInt;
  Height: LongInt;
  Left: LongInt;
  Top: LongInt;
begin
  if FOpen then
    Exit;
  FOpen := True;
  if ReadStartMenuOptions.Style = StartMenuClassic then
  begin
    FreeAndNil(FClassic);
    FClassic := TClassicStartMenu.Create;
    FClassic.OnClosed := @MenuClosed;
    FClassic.IsPinned := @TaskbarPinned;
    FClassic.OnPinChanged := @TaskbarPinChanged;
    FClassic.Open(Owner, Anchor);
    Exit;
  end;
  if FWindow = nil then
  begin
    FWindow := TStartMenuWindow.CreateStartMenu;
    FWindow.OnClosed := @MenuClosed;
    FWindow.OnRequest := @Requested;
    FWindow.IsTaskbarPinned := @TaskbarPinned;
    FWindow.OnTaskbarPinChanged := @TaskbarPinChanged;
  end;
  FWindow.Prepare(Width, Height);
  PlaceNextToTaskbar(Anchor, Width, Height, Left, Top);
  { Lined up with the Start button along a horizontal taskbar. }
  if IsHorizontal(TaskbarEdge) then
    Left := Anchor.Left;
  KeepOnDisplay(Left, Top, Width, Height);
  FWindow.Open(Left, Top);
end;

procedure TStartMenu.Close;
begin
  if FWindow <> nil then
    FWindow.CloseMenu;
end;

procedure TStartMenu.MenuClosed(Sender: TControl);
begin
  FOpen := False;
  if Assigned(FOnClosed) then
    FOnClosed(Sender);
end;

procedure TStartMenu.Requested(Request: TStartMenuRequest);
begin
  if Assigned(FOnRequest) then
    FOnRequest(Request);
end;

function TStartMenu.TaskbarPinned(const ProgramName: string): Boolean;
begin
  Result := Assigned(FIsPinned) and FIsPinned(ProgramName);
end;

procedure TStartMenu.TaskbarPinChanged(const ProgramName: string; Pinned: Boolean);
begin
  if Assigned(FOnPinChanged) then
    FOnPinChanged(ProgramName, Pinned);
end;

end.
