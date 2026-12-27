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
  The other programs' top-level windows, as the display server tells the
  shell about them (EventShellWindowChanged, EventShellWindowGone): each
  one's number, title, state, display, process and icon (its version;
  the icon itself is asked for when that is new, Desktop.TaskIcons), in
  the order they appeared, which is the order of the taskbar's buttons.
  Each change is said on the standard output ("task N STATE TITLE",
  "task-icon N NAME" - the theme's name, pictures or none -
  "task-gone N"), and OnChange lets the taskbar follow.
}
unit Desktop.WindowList;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol;

type
  TLongWordArray = array of LongWord;

  TTaskWindow = record
    Id: LongWord;
    Title: string;
    { ShellWindow* (Windowing.Protocol). }
    Flags: LongWord;
    DisplayNumber: LongInt;
    { The process of the program it belongs to. }
    ProcessId: QWord;
    { Its icon's version (Desktop.TaskIcons draws it). }
    IconVersion: LongWord;
    { The program it belongs to (Desktop.ProgramIdentity): what groups
      it on the taskbar. }
    ProgramName: string;
    { The virtual desktop it is on (ShellWindowAllDesktops in Flags: on
      every one). }
    Desktop: LongInt;
    { Its taskbar button's progress (TaskbarProgress*, 0 to
      TaskbarProgressMaximum). }
    ProgressState: LongWord;
    ProgressValue: LongInt;
  end;

  { A button under a window's thumbnail (RequestSetThumbnailButton). }
  TThumbnailButton = record
    Number: LongWord;
    Enabled: Boolean;
    IconName: string;
    Tooltip: string;
  end;
  TThumbnailButtons = array[0..MaximumThumbnailButtons - 1] of TThumbnailButton;

  { What a window's program asked its button to show besides its state:
    an overlay picture, thumbnail buttons. }
  TWindowExtras = record
    Id: LongWord;
    OverlayName: string;
    Buttons: TThumbnailButtons;
  end;

  TWindowListEvent = procedure of object;

  { A program whose last window went: kept a while, for the crash
    dialog (Desktop.CrashDialogs), which may hear of the crash after its
    windows have gone. }
  TGoneProgram = record
    ProcessId: QWord;
    Title: string;
    ProgramName: string;
    GoneAt: QWord;
  end;

  TWindowList = class
  private
    FWindows: array of TTaskWindow;
    FExtras: array of TWindowExtras;
    FGone: array of TGoneProgram;
    { The windows' numbers, the one active last first. }
    FActivationOrder: TLongWordArray;
    FOnChange: TWindowListEvent;
    procedure NoteGone(const Window: TTaskWindow);
    procedure NoteActivation(Id: LongWord);
    function ExtrasIndex(Id: LongWord; Make: Boolean): LongInt;
    function GetCount: LongInt;
    function GetWindow(Index: LongInt): TTaskWindow;
    procedure Changed;
  public
    { Takes an EventShellWindowChanged. }
    procedure TakeChange(const Message: TWindowMessage);
    procedure Remove(Id: LongWord);
    function IndexOf(Id: LongWord): LongInt;
    { The first window of process ProcessId, or -1. }
    function IndexOfProcess(ProcessId: QWord): LongInt;
    { Whether process ProcessId has a window, or had one until a moment
      ago (GoneProgramReach): its title and program name then. }
    function ProcessHadWindow(ProcessId: QWord; out Title, ProgramName: string): Boolean;
    { A window covers its display (full screen) and has the keyboard: a
      game or a film the shell puts nothing in front of. }
    function FullScreenIsActive: Boolean;
    { Whether window Index has a button: shown, or minimized. }
    function HasButton(Index: LongInt): Boolean;
    { Takes an EventShellWindowOverlay or an EventShellThumbnailButton. }
    procedure TakeExtras(const Message: TWindowMessage);
    { Window Id's overlay ('' none) and thumbnail buttons. }
    function OverlayOf(Id: LongWord): string;
    function ThumbnailButtonsOf(Id: LongWord): TThumbnailButtons;
    { Of Ids, the window active last (the first if none was). }
    function MostRecentlyActive(const Ids: TLongWordArray): LongWord;
    { Every window with a button, the one active last first. }
    function WindowsByActivation: TLongWordArray;
    { The windows of program ProgramName, in the list's order. }
    function WindowsOfProgram(const ProgramName: string): TLongWordArray;
    property Count: LongInt read GetCount;
    property Windows[Index: LongInt]: TTaskWindow read GetWindow; default;
    property OnChange: TWindowListEvent read FOnChange write FOnChange;
  end;

{ The state words "task" lines use: minimized, active, shown, hidden. }
function StateName(Flags: LongWord): string;

implementation

uses
  SysUtils,
  Sys.Time,
  Desktop.ProgramIdentity,
  Desktop.TaskIcons,
  Desktop.Report;

const
  GoneProgramReach = 120 * 1000;
  GoneProgramLimit = 32;

procedure TWindowList.NoteGone(const Window: TTaskWindow);
var
  Gone: TGoneProgram;
  Index: LongInt;
begin
  { Only the program's last window says what it was. }
  for Index := 0 to High(FWindows) do
    if (FWindows[Index].ProcessId = Window.ProcessId) and (FWindows[Index].Id <> Window.Id) then
      Exit;
  Gone.ProcessId := Window.ProcessId;
  Gone.Title := Window.Title;
  Gone.ProgramName := Window.ProgramName;
  Gone.GoneAt := UptimeMilliseconds;
  Insert(Gone, FGone, Length(FGone));
  if Length(FGone) > GoneProgramLimit then
    Delete(FGone, 0, 1);
end;

function TWindowList.ProcessHadWindow(ProcessId: QWord; out Title, ProgramName: string): Boolean;
var
  Index: LongInt;
begin
  Title := '';
  ProgramName := '';
  Index := IndexOfProcess(ProcessId);
  if Index >= 0 then
  begin
    Title := FWindows[Index].Title;
    ProgramName := FWindows[Index].ProgramName;
    Exit(True);
  end;
  for Index := High(FGone) downto 0 do
    if (FGone[Index].ProcessId = ProcessId) and (UptimeMilliseconds - FGone[Index].GoneAt < GoneProgramReach) then
    begin
      Title := FGone[Index].Title;
      ProgramName := FGone[Index].ProgramName;
      Exit(True);
    end;
  Result := False;
end;

function TWindowList.FullScreenIsActive: Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(FWindows) do
    if (FWindows[Index].Flags and (ShellWindowFullScreen or ShellWindowActive or ShellWindowVisible)) =
       (ShellWindowFullScreen or ShellWindowActive or ShellWindowVisible) then
      Exit(True);
  Result := False;
end;

function IndexOfLongWord(const List: TLongWordArray; Value: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(List) do
    if List[Index] = Value then
      Exit(Index);
  Result := -1;
end;

function StateName(Flags: LongWord): string;
begin
  if (Flags and ShellWindowMinimized) <> 0 then
    Result := 'minimized'
  else if (Flags and ShellWindowVisible) = 0 then
    Result := 'hidden'
  else if (Flags and ShellWindowActive) <> 0 then
    Result := 'active'
  else
    Result := 'shown';
end;

function TWindowList.GetCount: LongInt;
begin
  Result := Length(FWindows);
end;

function TWindowList.GetWindow(Index: LongInt): TTaskWindow;
begin
  Result := FWindows[Index];
end;

function TWindowList.IndexOf(Id: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FWindows) do
    if FWindows[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

function TWindowList.IndexOfProcess(ProcessId: QWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FWindows) do
    if FWindows[Index].ProcessId = ProcessId then
      Exit(Index);
  Result := -1;
end;

function TWindowList.HasButton(Index: LongInt): Boolean;
begin
  Result := (FWindows[Index].Flags and (ShellWindowVisible or ShellWindowMinimized)) <> 0;
end;

procedure TWindowList.Changed;
begin
  if Assigned(FOnChange) then
    FOnChange();
end;

procedure TWindowList.TakeChange(const Message: TWindowMessage);
var
  Index: LongInt;
begin
  Index := IndexOf(Message.Window);
  if Index < 0 then
  begin
    Index := Length(FWindows);
    SetLength(FWindows, Index + 1);
    FWindows[Index].Id := Message.Window;
  end;
  FWindows[Index].Title := MessageText(Message);
  FWindows[Index].Flags := Message.Flags;
  FWindows[Index].DisplayNumber := LongInt(Message.Code);
  FWindows[Index].ProcessId := QWord(LongWord(Message.Value));
  FWindows[Index].IconVersion := LongWord(Message.Width);
  FWindows[Index].Desktop := Message.Height;
  if (Message.Flags and ShellWindowActive) <> 0 then
    NoteActivation(Message.Window)
  else if IndexOfLongWord(FActivationOrder, Message.Window) < 0 then
    Insert(Message.Window, FActivationOrder, Length(FActivationOrder));
  FWindows[Index].ProgressState := LongWord(Message.Left);
  FWindows[Index].ProgressValue := Message.Top;
  if FWindows[Index].ProgramName = '' then
    FWindows[Index].ProgramName := ProgramNameOfProcess(FWindows[Index].ProcessId);
  { A process the kernel cannot name: the window is a program of its own. }
  if FWindows[Index].ProgramName = '' then
    FWindows[Index].ProgramName := Format('window-%u', [Message.Window]);
  SayInfo(Format('task %u %s %s', [Message.Window, StateName(Message.Flags), FWindows[Index].Title]));
  if UpdateTaskIcon(Message.Window, FWindows[Index].IconVersion) then
    Say(Format('task-icon %u %s', [Message.Window, TaskIconDescription(Message.Window)]));
  Changed;
end;

procedure TWindowList.Remove(Id: LongWord);
var
  Index: LongInt;
  ProcessId: QWord;
begin
  Index := IndexOf(Id);
  if Index < 0 then
    Exit;
  ProcessId := FWindows[Index].ProcessId;
  NoteGone(FWindows[Index]);
  while Index < High(FWindows) do
  begin
    FWindows[Index] := FWindows[Index + 1];
    Inc(Index);
  end;
  SetLength(FWindows, Length(FWindows) - 1);
  Index := ExtrasIndex(Id, False);
  if Index >= 0 then
    Delete(FExtras, Index, 1);
  Index := IndexOfLongWord(FActivationOrder, Id);
  if Index >= 0 then
    Delete(FActivationOrder, Index, 1);
  ForgetTaskIcon(Id);
  { A process number may be used again by another program. }
  if IndexOfProcess(ProcessId) < 0 then
    ForgetProcessName(ProcessId);
  Say(Format('task-gone %u', [Id]));
  Changed;
end;

function TWindowList.ExtrasIndex(Id: LongWord; Make: Boolean): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FExtras) do
    if FExtras[Index].Id = Id then
      Exit(Index);
  Result := -1;
  if not Make then
    Exit;
  Result := Length(FExtras);
  SetLength(FExtras, Result + 1);
  FExtras[Result] := Default(TWindowExtras);
  FExtras[Result].Id := Id;
end;

procedure TWindowList.TakeExtras(const Message: TWindowMessage);
var
  Index: LongInt;
  Text: string;
  Tab: LongInt;
  Button: TThumbnailButton;
begin
  Index := ExtrasIndex(Message.Window, True);
  if Message.Kind = EventShellWindowOverlay then
  begin
    FExtras[Index].OverlayName := MessageText(Message);
    Say(Format('task-overlay %u %s', [Message.Window, FExtras[Index].OverlayName]));
  end
  else if Message.Code < MaximumThumbnailButtons then
  begin
    Text := MessageText(Message);
    Tab := Pos(#9, Text);
    if Tab = 0 then
      Tab := Length(Text) + 1;
    Button.Number := LongWord(Message.Value);
    Button.Enabled := (Message.Flags and ThumbnailButtonDisabled) = 0;
    Button.IconName := Copy(Text, 1, Tab - 1);
    Button.Tooltip := Copy(Text, Tab + 1, MaxInt);
    FExtras[Index].Buttons[Message.Code] := Button;
    Say(Format('task-thumbnail-button %u %u %u %s', [Message.Window, Message.Code, Button.Number, Button.Tooltip]));
  end;
  Changed;
end;

function TWindowList.OverlayOf(Id: LongWord): string;
var
  Index: LongInt;
begin
  Index := ExtrasIndex(Id, False);
  if Index < 0 then
    Result := ''
  else
    Result := FExtras[Index].OverlayName;
end;

function TWindowList.ThumbnailButtonsOf(Id: LongWord): TThumbnailButtons;
var
  Index: LongInt;
begin
  Index := ExtrasIndex(Id, False);
  if Index < 0 then
    Result := Default(TThumbnailButtons)
  else
    Result := FExtras[Index].Buttons;
end;

function TWindowList.WindowsOfProgram(const ProgramName: string): TLongWordArray;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to High(FWindows) do
    if FWindows[Index].ProgramName = ProgramName then
      Insert(FWindows[Index].Id, Result, Length(Result));
end;

procedure TWindowList.NoteActivation(Id: LongWord);
var
  Index: LongInt;
begin
  Index := IndexOfLongWord(FActivationOrder, Id);
  if Index = 0 then
    Exit;
  if Index > 0 then
    Delete(FActivationOrder, Index, 1);
  Insert(Id, FActivationOrder, 0);
end;

function TWindowList.MostRecentlyActive(const Ids: TLongWordArray): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  if Length(Ids) = 0 then
    Exit;
  Result := Ids[0];
  for Index := 0 to High(FActivationOrder) do
    if IndexOfLongWord(Ids, FActivationOrder[Index]) >= 0 then
      Exit(FActivationOrder[Index]);
end;

function TWindowList.WindowsByActivation: TLongWordArray;
var
  Index: LongInt;
  Place: LongInt;
begin
  Result := nil;
  for Index := 0 to High(FActivationOrder) do
  begin
    Place := IndexOf(FActivationOrder[Index]);
    if (Place >= 0) and HasButton(Place) then
      Insert(FActivationOrder[Index], Result, Length(Result));
  end;
end;

end.
