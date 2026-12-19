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
  The Messages and progress page: message boxes with any buttons and
  sign (the combo boxes), a choice box (buttons of the program's own
  and a check box), a tooltip shown and hidden by the program, a
  progress dialog over a pretend copy (pause it, cancel it, open its
  details), a preferences window with panes, and dialogs made of
  their parts - modal and modeless. Ctrl+M asks the window's own
  question from anywhere.

  It prints:

    message N             the message box's answer (TDialog results)
    choice N 0|1          the choice box's button and its check box
    progress PERCENT|done|cancelled  the progress dialog
    paused 0|1            it was paused or resumed
    preferences ok|cancelled  the preferences window
    dialog N              the made dialog's answer (modal)
    modeless closed N     the modeless one was closed
}
unit Gallery.MessagesPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.Dialogs,
  Controls.ProgressDialog,
  Controls.Timers,
  Gallery.PageBase;

type
  TMessagesPage = class(TGalleryPage)
  private
    FButtonsBox: TComboBox;
    FSignBox: TComboBox;
    FTooltipButton: TButton;
    FProgress: TProgressDialog;
    FTimer: TTimer;
    FCopied: QWord;
    FModeless: TDialog;
    FChoiceChecked: Boolean;
    procedure BuildMessageBoxes;
    procedure BuildOthers;
    procedure MessageClicked(Sender: TControl);
    procedure ChoiceClicked(Sender: TControl);
    procedure TooltipClicked(Sender: TControl);
    procedure HideTooltipClicked(Sender: TControl);
    procedure ProgressClicked(Sender: TControl);
    procedure ProgressTicked(Sender: TTimer);
    procedure ProgressPaused(Sender: TProgressDialog; Paused: Boolean);
    procedure PreferencesClicked(Sender: TControl);
    procedure DialogClicked(Sender: TControl);
    procedure ModelessClicked(Sender: TControl);
    procedure ModelessClosed(Dialog: TDialog);
    procedure EndProgress;
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Labels,
  Controls.Toggles,
  Controls.Panels,
  Controls.MessageBoxes,
  Controls.Tooltips,
  Controls.PreferencesWindow;

const
  ButtonsNames: array[TMessageButtons] of string = ('OK', 'OK, Cancel', 'Yes, No', 'Yes, No, Cancel');
  SignNames: array[TMessageSign] of string = ('None', 'Information', 'Warning', 'Error', 'Question');
  CopyTotal = 64 * 1024 * 1024;
  CopyStep = 1024 * 1024;
  CopyInterval = 80;
  ButtonWidth = 160;

procedure TMessagesPage.Build;
begin
  BuildMessageBoxes;
  BuildOthers;
end;

destructor TMessagesPage.Destroy;
begin
  FTimer.Free;
  FProgress.Free;
  FModeless.Free;
  inherited Destroy;
end;

procedure TMessagesPage.BuildMessageBoxes;
var
  Group: TGroupBox;
  Buttons: TMessageButtons;
  Sign: TMessageSign;
begin
  Group := AddSection('Message boxes', PageMargin, PageMargin, 250, 120);
  AddCaption(Group, '&Buttons:', 10, 24, 70);
  FButtonsBox := TComboBox.Create(Group);
  FButtonsBox.SetBounds(84, 20, 150, 22);
  for Buttons := Low(TMessageButtons) to High(TMessageButtons) do
    FButtonsBox.Items.Add(ButtonsNames[Buttons]);
  FButtonsBox.ItemIndex := Ord(MessageYesNoCancel);
  AddCaption(Group, 'Si&gn:', 10, 52, 70);
  FSignBox := TComboBox.Create(Group);
  FSignBox.SetBounds(84, 48, 150, 22);
  for Sign := Low(TMessageSign) to High(TMessageSign) do
    FSignBox.Items.Add(SignNames[Sign]);
  FSignBox.ItemIndex := Ord(SignWarning);
  AddCommand(Group, '&Show', 84, 80, 60, @MessageClicked);
  AddCommand(Group, '&Choice box', 150, 80, 92, @ChoiceClicked).Hint :=
    'Buttons of the program''s own and a check box';
end;

procedure TMessagesPage.BuildOthers;
const
  Left = 274;
begin
  FTooltipButton := AddCommand(Self, 'Show a &tooltip', Left, PageMargin, ButtonWidth, @TooltipClicked);
  AddCommand(Self, '&Hide it', Left + ButtonWidth + 6, PageMargin, 80, @HideTooltipClicked);
  AddCommand(Self, '&Progress dialog...', Left, PageMargin + 32, ButtonWidth, @ProgressClicked).Hint :=
    'A pretend copy: pause it, cancel it, open its details';
  AddCommand(Self, 'P&references window...', Left, PageMargin + 64, ButtonWidth, @PreferencesClicked);
  AddCommand(Self, '&Made dialog...', Left, PageMargin + 96, ButtonWidth, @DialogClicked).Hint :=
    'A dialog made of a label and buttons';
  AddCommand(Self, 'M&odeless dialog...', Left, PageMargin + 128, ButtonWidth, @ModelessClicked).Hint :=
    'The same, the window still taking input';
  AddNote(Self, 'Ctrl+M asks the window''s own question from any page; the status bar''s context menu is ' +
    'longer than the screen.', PageMargin, 140, 250, 90);
end;

procedure TMessagesPage.MessageClicked(Sender: TControl);
var
  Answer: LongInt;
begin
  Answer := ShowMessageBox('Message', 'A message box with the buttons and sign chosen.' + #10 +
    'A second line of text.', TMessageButtons(FButtonsBox.ItemIndex), TMessageSign(FSignBox.ItemIndex),
    Context.Window);
  Log('message ' + IntToStr(Answer));
end;

procedure TMessagesPage.ChoiceClicked(Sender: TControl);
var
  Options: TChoiceBoxOptions;
  Chosen: LongInt;
begin
  Options := Default(TChoiceBoxOptions);
  SetLength(Options.Captions, 3);
  Options.Captions[0] := '&Save';
  Options.Captions[1] := 'Do&n''t save';
  Options.Captions[2] := 'Cancel';
  Options.CancelIndex := 2;
  Options.CheckBoxText := '&Do this every time';
  Options.Checked := FChoiceChecked;
  Chosen := ShowChoiceBox('Choice', 'Save the changes to "notes.txt"?', Options, SignQuestion, Context.Window);
  FChoiceChecked := Options.Checked;
  Log(Format('choice %d %d', [Chosen, Ord(Options.Checked)]));
end;

procedure TMessagesPage.TooltipClicked(Sender: TControl);
var
  Box: TRectangle;
begin
  Box := FTooltipButton.PixelBounds;
  ShowTooltip(Context.Window, 'A tooltip the program shows' + #10 + 'where it likes',
    Context.Window.ScreenLeft + Unscaled((Box.Left + Box.Right) div 2), Context.Window.ScreenTop + Unscaled(Box.Top));
end;

procedure TMessagesPage.HideTooltipClicked(Sender: TControl);
begin
  HideTooltip;
end;

procedure TMessagesPage.ProgressClicked(Sender: TControl);
begin
  if FProgress <> nil then
    Exit;
  FCopied := 0;
  FProgress := TProgressDialog.CreateProgress(Context.Window, 'Copying');
  FProgress.SetHeading('Copying 64 items from Pictures to Backup');
  FProgress.OnPauseChanged := @ProgressPaused;
  FProgress.Show;
  FTimer := TTimer.Create(Context.Window);
  FTimer.Interval := CopyInterval;
  FTimer.OnTimer := @ProgressTicked;
  Log('progress 0');
end;

procedure TMessagesPage.ProgressTicked(Sender: TTimer);
begin
  if FProgress.Cancelled then
  begin
    Log('progress cancelled');
    EndProgress;
    Exit;
  end;
  if FProgress.Paused then
    Exit;
  Inc(FCopied, CopyStep);
  FProgress.UpdateProgress(FCopied, CopyTotal, FCopied div CopyStep, CopyTotal div CopyStep,
    'picture-' + IntToStr(FCopied div CopyStep) + '.png');
  if FCopied mod (16 * CopyStep) = 0 then
    Log('progress ' + IntToStr(FCopied * 100 div CopyTotal));
  if FCopied >= CopyTotal then
  begin
    Log('progress done');
    EndProgress;
  end;
end;

procedure TMessagesPage.ProgressPaused(Sender: TProgressDialog; Paused: Boolean);
begin
  Log('paused ' + IntToStr(Ord(Paused)));
end;

{ From the timer: the dialog's own buttons are not in the middle of a
  click. }
procedure TMessagesPage.EndProgress;
begin
  FreeAndNil(FTimer);
  FreeAndNil(FProgress);
end;

procedure TMessagesPage.PreferencesClicked(Sender: TControl);
var
  Window: TPreferencesWindow;
  Pane: TControl;
begin
  Window := TPreferencesWindow.CreatePreferences('Preferences', 420, 300, Context.Window);
  try
    Pane := Window.AddPane('General', 'app-settings');
    AddOption(Pane, 'Open the last &files at start', 12, 12, True, nil);
    AddOption(Pane, 'Check for &updates', 12, 36, False, nil);
    Pane := Window.AddPane('Appearance', 'app-themes');
    AddOption(Pane, 'Show the &status bar', 12, 12, True, nil);
    AddOption(Pane, 'Show the &toolbar', 12, 36, True, nil);
    Pane := Window.AddPane('Privacy', 'action-lock');
    AddNote(Pane, 'A third pane: Ctrl+Tab goes round them.', 12, 12, 300, 40);
    if Window.Execute then
      Log('preferences ok')
    else
      Log('preferences cancelled');
  finally
    Window.Free;
  end;
end;

procedure TMessagesPage.DialogClicked(Sender: TControl);
var
  Dialog: TDialog;
begin
  Dialog := TDialog.CreateDialog('Made dialog', 300, 120, Context.Window);
  try
    AddNote(Dialog.Root, 'A dialog made of its parts: a label and three buttons, Enter and Escape on two.', 12, 12,
      276, 40);
    Dialog.AddButton('&Yes', ResultYes, 48, 80, 75, 23, True);
    Dialog.AddButton('&No', ResultNo, 129, 80, 75, 23);
    Dialog.AddButton('Cancel', ResultCancel, 210, 80, 75, 23, False, True);
    Log('dialog ' + IntToStr(Dialog.ShowModal));
  finally
    Dialog.Free;
  end;
end;

{ Made once and kept: closing it hides it. }
procedure TMessagesPage.ModelessClicked(Sender: TControl);
begin
  if FModeless = nil then
  begin
    FModeless := TDialog.CreateDialog('Modeless dialog', 300, 100, Context.Window);
    AddNote(FModeless.Root, 'Modeless: the gallery still takes input.', 12, 12, 276, 30);
    FModeless.AddButton('Close', ResultOk, 213, 60, 75, 23, True, True);
    FModeless.OnClosed := @ModelessClosed;
  end;
  FModeless.ShowModeless;
end;

procedure TMessagesPage.ModelessClosed(Dialog: TDialog);
begin
  Log('modeless closed ' + IntToStr(Dialog.ModalResult));
end;

end.
