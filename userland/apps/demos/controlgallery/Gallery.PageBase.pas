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
  What every page of the control gallery is built on.

  A page (TGalleryPage) is a scroll box filling its tab: its controls
  are placed at fixed logical positions (a design about 540 wide) and
  it scrolls up and down when the window is too small for them. Build
  makes them, once, the first time the page is shown.

  The page's helpers make what most pages have: group boxes for the
  sections, captions and notes, option boxes that change the shown
  controls' properties (each logged as "option CAPTION on|off"), an
  Enabled option that enables or disables every control registered as
  the page's subject, and the event log's lines: a watched control's
  clicks ("NAME clicked"), changes ("NAME: STATE", Gallery.Describe)
  and, while the log's box says so, the focus coming to it ("focus
  NAME").

  The context (TGalleryContext) is what pages share: the window, the
  event log, the gallery's pictures and a way to show another page.
}
unit Gallery.PageBase;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.Toggles,
  Controls.Panels,
  Controls.ScrollBox,
  Controls.ImageList,
  Gallery.EventLog;

type
  TNavigateEvent = procedure(const PageId: string) of object;

  TGalleryContext = class
  private
    FWindow: TControlWindow;
    FLog: TEventLog;
    FImages: TImageList;
    FOnNavigate: TNavigateEvent;
    FTellsPlaces: Boolean;
  public
    constructor Create(AWindow: TControlWindow; ALog: TEventLog; AImages: TImageList);
    { A line in the event log (and on the standard output). }
    procedure Say(const Text: string);
    { "place NAME X Y" for a control of the gallery's window. }
    procedure TellPlace(const Name: string; Control: TControl; X, Y: LongInt);
    procedure TellMiddle(const Name: string; Control: TControl);
    { Shows the page whose id is PageId. }
    procedure Navigate(const PageId: string);
    property Window: TControlWindow read FWindow;
    property Log: TEventLog read FLog;
    { The gallery's pictures (Gallery.Artwork), 16 x 16. }
    property Images: TImageList read FImages;
    property OnNavigate: TNavigateEvent read FOnNavigate write FOnNavigate;
    { Pages tell their places when shown (from when the window has
      shown itself). }
    property TellsPlaces: Boolean read FTellsPlaces write FTellsPlaces;
  end;

  TGalleryPage = class;

  { An option box's handler, run after its change is logged. }
  TOptionBinding = class
  private
    FPage: TGalleryPage;
    FBox: TCheckBox;
    FHandler: TControlEvent;
    procedure BoxChanged(Sender: TControl);
  end;

  TGalleryPage = class(TScrollBox)
  private
    FContext: TGalleryContext;
    FWatched: TStringList;
    FSubjects: TFPList;
    FBindings: TFPList;
    FIsShown: Boolean;
    { While Build runs: the values it sets are not the user's events. }
    FBuilding: Boolean;
    procedure WatchedClicked(Sender: TControl);
    procedure WatchedChanged(Sender: TControl);
    procedure WatchedEntered(Sender: TControl; Other: TControl);
    procedure EnabledOptionChanged(Sender: TControl);
  protected
    { Makes the page's controls. }
    procedure Build; virtual; abstract;
    { The name Control was watched by ('' if it is not). }
    function WatchedName(Control: TControl): string;
    { Logs Control's clicks (buttons), changes and focus as Name. }
    procedure Watch(Control: TControl; const Name: string);
    { Logs only the focus coming to Control (its other events are the
      page's own). }
    procedure WatchFocus(Control: TControl; const Name: string);
    { Watched, and enabled or disabled by the Enabled option. }
    procedure AddSubject(Control: TControl; const Name: string);
    { Enabled or disabled by the Enabled option only. }
    procedure AddToEnabled(Control: TControl);
    function AddSection(const Caption: string; Left, Top, Width, Height: LongInt): TGroupBox;
    function AddCaption(AParent: TControl; const Caption: string; Left, Top, Width: LongInt): TLabel;
    { Wrapped text, no mnemonic. }
    function AddNote(AParent: TControl; const NoteText: string; Left, Top, Width, Height: LongInt): TLabel;
    function AddOption(AParent: TControl; const Caption: string; Left, Top: LongInt; Checked: Boolean;
      Handler: TControlEvent): TCheckBox;
    { "Enabled": every subject enabled or not. }
    function AddEnabledOption(AParent: TControl; Left, Top: LongInt): TCheckBox;
    function AddCommand(AParent: TControl; const Caption: string; Left, Top, Width: LongInt;
      Handler: TControlEvent): TButton;
    procedure Log(const Line: string);
    procedure TellPlace(const Name: string; Control: TControl; X, Y: LongInt);
    procedure TellMiddle(const Name: string; Control: TControl);
  public
    constructor CreatePage(AParent: TControl; AContext: TGalleryContext); virtual;
    destructor Destroy; override;
    { The page was shown (its places are told) or hidden. }
    procedure PageShown; virtual;
    procedure PageHidden; virtual;
    { Where the controls a test clicks are ("place" lines). }
    procedure TellPlaces; virtual;
    property Context: TGalleryContext read FContext;
    { Between PageShown and PageHidden. }
    property IsShown: Boolean read FIsShown;
  end;

  TGalleryPageClass = class of TGalleryPage;

const
  { Logical units: the gap round a page's content and between sections. }
  PageMargin = 8;
  SectionGap = 8;
  { How wide a page's design is. }
  PageWidth = 540;

implementation

uses
  SysUtils,
  Controls.ToolBar,
  Gallery.Describe,
  Gallery.Output;

const
  OnOff: array[Boolean] of string = ('off', 'on');

{ --- TGalleryContext --------------------------------------------------------- }

constructor TGalleryContext.Create(AWindow: TControlWindow; ALog: TEventLog; AImages: TImageList);
begin
  inherited Create;
  FWindow := AWindow;
  FLog := ALog;
  FImages := AImages;
end;

procedure TGalleryContext.Say(const Text: string);
begin
  FLog.Add(Text);
end;

procedure TGalleryContext.TellPlace(const Name: string; Control: TControl; X, Y: LongInt);
begin
  Gallery.Output.TellPlace(FWindow, Name, Control, X, Y);
end;

procedure TGalleryContext.TellMiddle(const Name: string; Control: TControl);
begin
  Gallery.Output.TellMiddle(FWindow, Name, Control);
end;

procedure TGalleryContext.Navigate(const PageId: string);
begin
  if Assigned(FOnNavigate) then
    FOnNavigate(PageId);
end;

{ --- TOptionBinding ---------------------------------------------------------- }

procedure TOptionBinding.BoxChanged(Sender: TControl);
begin
  FPage.Log('option ' + StringReplace(FBox.Text, '&', '', [rfReplaceAll]) + ' ' + OnOff[FBox.Checked]);
  if Assigned(FHandler) then
    FHandler(FBox);
end;

{ --- TGalleryPage ------------------------------------------------------------ }

constructor TGalleryPage.CreatePage(AParent: TControl; AContext: TGalleryContext);
begin
  inherited Create(AParent);
  FContext := AContext;
  FWatched := TStringList.Create;
  FSubjects := TFPList.Create;
  FBindings := TFPList.Create;
  Align := AlignClient;
  FBuilding := True;
  try
    Build;
  finally
    FBuilding := False;
  end;
end;

destructor TGalleryPage.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FBindings.Count - 1 do
    TObject(FBindings[Index]).Free;
  FBindings.Free;
  FSubjects.Free;
  FWatched.Free;
  inherited Destroy;
end;

procedure TGalleryPage.PageShown;
begin
  FIsShown := True;
  if FContext.TellsPlaces then
    TellPlaces;
end;

procedure TGalleryPage.PageHidden;
begin
  FIsShown := False;
end;

procedure TGalleryPage.TellPlaces;
begin
end;

function TGalleryPage.WatchedName(Control: TControl): string;
var
  Index: LongInt;
begin
  Index := FWatched.IndexOfObject(Control);
  if Index >= 0 then
    Result := FWatched[Index]
  else
    Result := '';
end;

procedure TGalleryPage.Watch(Control: TControl; const Name: string);
begin
  WatchFocus(Control, Name);
  if ((Control is TButton) or (Control is TToolButton)) and not Assigned(Control.OnClick) then
    Control.OnClick := @WatchedClicked;
  if not Assigned(Control.OnChange) then
    Control.OnChange := @WatchedChanged;
end;

procedure TGalleryPage.WatchFocus(Control: TControl; const Name: string);
begin
  if FWatched.IndexOfObject(Control) < 0 then
    FWatched.AddObject(Name, Control);
  Control.OnEnter := @WatchedEntered;
end;

procedure TGalleryPage.AddSubject(Control: TControl; const Name: string);
begin
  Watch(Control, Name);
  FSubjects.Add(Control);
end;

procedure TGalleryPage.AddToEnabled(Control: TControl);
begin
  FSubjects.Add(Control);
end;

procedure TGalleryPage.WatchedClicked(Sender: TControl);
begin
  Log(WatchedName(Sender) + ' clicked');
end;

procedure TGalleryPage.WatchedChanged(Sender: TControl);
var
  State: string;
begin
  State := DescribeState(Sender);
  if State = '' then
    Log(WatchedName(Sender) + ' changed')
  else
    Log(WatchedName(Sender) + ': ' + State);
end;

procedure TGalleryPage.WatchedEntered(Sender: TControl; Other: TControl);
begin
  if FContext.Log.LogsFocus then
    Log('focus ' + WatchedName(Sender));
end;

procedure TGalleryPage.EnabledOptionChanged(Sender: TControl);
var
  Index: LongInt;
begin
  for Index := 0 to FSubjects.Count - 1 do
    TControl(FSubjects[Index]).Enabled := TCheckBox(Sender).Checked;
end;

function TGalleryPage.AddSection(const Caption: string; Left, Top, Width, Height: LongInt): TGroupBox;
begin
  Result := TGroupBox.Create(Self);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, Height);
end;

function TGalleryPage.AddCaption(AParent: TControl; const Caption: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, 18);
end;

function TGalleryPage.AddNote(AParent: TControl; const NoteText: string; Left, Top, Width, Height: LongInt): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.ShowsMnemonic := False;
  Result.WordWrap := True;
  Result.Text := NoteText;
  Result.SetBounds(Left, Top, Width, Height);
end;

function TGalleryPage.AddOption(AParent: TControl; const Caption: string; Left, Top: LongInt; Checked: Boolean;
  Handler: TControlEvent): TCheckBox;
var
  Binding: TOptionBinding;
begin
  Result := TCheckBox.Create(AParent);
  Result.Text := Caption;
  Result.Checked := Checked;
  Result.SetBounds(Left, Top, 0, 20);
  Result.AutoSize := True;
  Binding := TOptionBinding.Create;
  Binding.FPage := Self;
  Binding.FBox := Result;
  Binding.FHandler := Handler;
  FBindings.Add(Binding);
  Result.OnChange := @Binding.BoxChanged;
end;

function TGalleryPage.AddEnabledOption(AParent: TControl; Left, Top: LongInt): TCheckBox;
begin
  Result := AddOption(AParent, 'Enabled', Left, Top, True, @EnabledOptionChanged);
  Result.Hint := 'Enables or disables the controls on this page';
end;

function TGalleryPage.AddCommand(AParent: TControl; const Caption: string; Left, Top, Width: LongInt;
  Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(AParent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, 23);
  Result.OnClick := Handler;
end;

procedure TGalleryPage.Log(const Line: string);
begin
  if FBuilding then
    Exit;
  FContext.Say(Line);
end;

procedure TGalleryPage.TellPlace(const Name: string; Control: TControl; X, Y: LongInt);
begin
  FContext.TellPlace(Name, Control, X, Y);
end;

procedure TGalleryPage.TellMiddle(const Name: string; Control: TControl);
begin
  FContext.TellMiddle(Name, Control);
end;

end.
