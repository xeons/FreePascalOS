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
  The gallery's first page, a small form: a label and an edit box, a
  check box, two radio buttons in a group box, a scroll bar driving a
  progress bar, a colour swatch (a control made here, from the base
  every control uses, that posts a message of the program's own when
  clicked), OK and Cancel (Enter and Escape while the page shows). The
  captions have mnemonics: Alt+N goes to the edit box, Alt+R toggles
  the check box, Alt+S and Alt+L choose a size, Alt+O presses OK. The
  edit box has the focus when the gallery starts.

  It prints:

    edit TEXT              the edit box's text changed
    check 1 / check 0      the check box
    radio NAME             a radio button was chosen
    scroll N               the scroll bar moved to N
    swatch N               the swatch was clicked (its colour number)
    clicked NAME           OK or Cancel
    place NAME X Y         edit-name (a point on the edit box),
                           radio-large, scroll-arrow (the scroll bar's
                           right arrow) and swatch, whenever the page is
                           shown or the scale changes
}
unit Gallery.FormPage;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Messages,
  Drawing.Canvas,
  Controls.Base,
  Controls.Labels,
  Controls.Panels,
  Controls.Buttons,
  Controls.Toggles,
  Controls.EditBox,
  Controls.ProgressBar,
  Controls.ScrollBar,
  Gallery.PageBase;

type
  { A control made here: a colour that changes when clicked, told to
    the page by a posted message. }
  TSwatch = class(TControl)
  private
    FColorIndex: LongInt;
    FReceiver: TMessageReceiver;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
  public
    property ColorIndex: LongInt read FColorIndex;
    property Receiver: TMessageReceiver read FReceiver write FReceiver;
  end;

  TFormPage = class(TGalleryPage)
  private
    FEdit: TEditBox;
    FCheck: TCheckBox;
    FLarge: TRadioButton;
    FScroll: TScrollBar;
    FProgress: TProgressBar;
    FSwatch: TSwatch;
    FOk: TButton;
    FCancel: TButton;
    procedure ChildNotified(Sender: TControl; Child: TControl; Code: LongWord);
    procedure BuildOptions;
    procedure DefaultChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    procedure PageShown; override;
    procedure PageHidden; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Bevels,
  Windowing.Connection,
  Controls.Text;

const
  MessageSwatchChanged = MessageUser + 1;
  SwatchColors: array[0..3] of TColor = ($FFC03030, $FF30A040, $FF3050C0, $FFE0B020);

procedure TSwatch.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  FillRectangle(Canvas, Box, SwatchColors[FColorIndex]);
  DrawBevel(Canvas, Box, SunkenBevel($FFFFFFFF, $FFE2DED6, $FF7E7A72, $FF35322D));
end;

procedure TSwatch.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  FColorIndex := (FColorIndex + 1) mod Length(SwatchColors);
  Invalidate;
  { Queued, delivered by the message loop. }
  if FReceiver <> nil then
    PostMessage(FReceiver, MessageSwatchChanged, FColorIndex);
end;

procedure TFormPage.Build;
var
  Caption: TLabel;
  Group: TGroupBox;
  Small: TRadioButton;
begin
  AddNote(Self, 'A small form. Enter presses OK and Escape Cancel while this page shows; the coloured square ' +
    'is a control this program made itself.', PageMargin, PageMargin, 520, 34);
  Caption := TLabel.Create(Self);
  Caption.Text := '&Name:';
  Caption.SetBounds(PageMargin, 52, 60, 20);
  FEdit := TEditBox.Create(Self);
  FEdit.SetBounds(76, 50, 200, 22);
  FEdit.Placeholder := 'Your name';
  FCheck := TCheckBox.Create(Self);
  FCheck.Text := '&Remember';
  FCheck.SetBounds(PageMargin, 82, 120, 20);
  Group := TGroupBox.Create(Self);
  Group.Text := 'Si&ze';
  Group.SetBounds(PageMargin, 108, 160, 70);
  Small := TRadioButton.Create(Group);
  Small.Text := '&Small';
  Small.SetBounds(10, 20, 120, 20);
  Small.Checked := True;
  FLarge := TRadioButton.Create(Group);
  FLarge.Text := '&Large';
  FLarge.SetBounds(10, 42, 120, 20);
  FScroll := TScrollBar.Create(Self);
  FScroll.Kind := ScrollHorizontal;
  FScroll.SetBounds(PageMargin, 188, 268, 16);
  FScroll.SetRange(0, 110, 10);
  FProgress := TProgressBar.Create(Self);
  FProgress.SetBounds(PageMargin, 212, 268, 18);
  FSwatch := TSwatch.Create(Self);
  FSwatch.SetBounds(300, 50, 56, 56);
  FSwatch.Receiver := Self;
  FSwatch.Hint := 'A control made by this program'#10'(click it for another colour)';
  FOk := TButton.Create(Self);
  FOk.Text := '&OK';
  FOk.IsDefault := True;
  FOk.SetBounds(120, 244, 75, 23);
  FOk.Hint := 'Logs the form (Enter)';
  FCancel := TButton.Create(Self);
  FCancel.Text := 'Cancel';
  FCancel.SetBounds(203, 244, 75, 23);
  FCancel.Hint := 'Logs Cancel (Escape)';
  BuildOptions;
  { Every child's notification, in one place (the group's go to it). }
  OnNotify := @ChildNotified;
  Group.OnNotify := @ChildNotified;
  WatchFocus(FEdit, 'name box');
  WatchFocus(FCheck, 'remember box');
  FEdit.SetFocus;
end;

procedure TFormPage.BuildOptions;
var
  Options: TGroupBox;
begin
  Options := AddSection('Options', 380, 46, 150, 100);
  AddEnabledOption(Options, 10, 22);
  AddOption(Options, 'OK is the &default', 10, 46, True, @DefaultChanged);
  AddToEnabled(FEdit);
  AddToEnabled(FCheck);
  AddToEnabled(FScroll);
  AddToEnabled(FOk);
end;

procedure TFormPage.DefaultChanged(Sender: TControl);
begin
  FOk.IsDefault := TCheckBox(Sender).Checked;
  if FOk.IsDefault then
    Context.Window.DefaultControl := FOk
  else
    Context.Window.DefaultControl := nil;
end;

procedure TFormPage.ChildNotified(Sender: TControl; Child: TControl; Code: LongWord);
begin
  if (Child = FEdit) and (Code = NotifyChanged) then
    Log('edit ' + FEdit.Text)
  else if (Child = FCheck) and (Code = NotifyChanged) then
    Log('check ' + IntToStr(Ord(FCheck.Checked)))
  else if (Child is TRadioButton) and (Code = NotifyChanged) and TRadioButton(Child).Checked then
    Log('radio ' + TextWithoutMnemonic(Child.Text))
  else if (Child = FScroll) and (Code = NotifyChanged) then
  begin
    FProgress.Position := FScroll.Position;
    Log('scroll ' + IntToStr(FScroll.Position));
  end
  else if ((Child = FOk) or (Child = FCancel)) and (Code = NotifyClicked) then
    Log('clicked ' + TextWithoutMnemonic(Child.Text));
end;

procedure TFormPage.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code = MessageSwatchChanged then
    Log('swatch ' + IntToStr(Message.Parameter1))
  else
    inherited ReceiveMessage(Message);
end;

procedure TFormPage.PageShown;
begin
  if FOk.IsDefault then
    Context.Window.DefaultControl := FOk;
  Context.Window.CancelControl := FCancel;
  inherited PageShown;
end;

procedure TFormPage.PageHidden;
begin
  if Context.Window.DefaultControl = FOk then
    Context.Window.DefaultControl := nil;
  if Context.Window.CancelControl = FCancel then
    Context.Window.CancelControl := nil;
  inherited PageHidden;
end;

procedure TFormPage.TellPlaces;
begin
  TellPlace('edit-name', FEdit, RectangleWidth(FEdit.PixelBounds) * 3 div 4, RectangleHeight(FEdit.PixelBounds) div 2);
  TellMiddle('radio-large', FLarge);
  TellPlace('scroll-arrow', FScroll, RectangleWidth(FScroll.PixelBounds) - Scaled(8),
    RectangleHeight(FScroll.PixelBounds) div 2);
  TellMiddle('swatch', FSwatch);
end;

end.
