{ The form of lclmenus: a main menu with submenus, check and radio
  items, shortcuts, a disabled item, a right-justified Help menu and a
  dynamic Recent submenu filled in its OnClick; a pop-up menu on the
  memo; and an item for every common dialog (each with a shortcut), whose
  result shows in the label, and the find and replace dialogs searching
  the memo. A timer counts in the status line, also while a dialog is
  open. Every choice is told on the standard output ("lclmenus: ..."). }
unit MenusMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, StdCtrls, ExtCtrls, Menus, Dialogs;

type

  { TMenusForm }

  TMenusForm = class(TForm)
    MainMenu: TMainMenu;
    FileMenu: TMenuItem;
    NewItem: TMenuItem;
    OpenItem: TMenuItem;
    SaveItem: TMenuItem;
    FolderItem: TMenuItem;
    FileLine: TMenuItem;
    RecentMenu: TMenuItem;
    RecentPlaceholder: TMenuItem;
    FileLine2: TMenuItem;
    ExitItem: TMenuItem;
    EditMenu: TMenuItem;
    WrapItem: TMenuItem;
    BoldItem: TMenuItem;
    EditLine: TMenuItem;
    SmallItem: TMenuItem;
    MediumItem: TMenuItem;
    LargeItem: TMenuItem;
    EditLine2: TMenuItem;
    DisabledItem: TMenuItem;
    FormatMenu: TMenuItem;
    FontItem: TMenuItem;
    ColourItem: TMenuItem;
    FindItem: TMenuItem;
    ReplaceItem: TMenuItem;
    HelpMenu: TMenuItem;
    AboutItem: TMenuItem;
    MemoMenu: TPopupMenu;
    ClearItem: TMenuItem;
    StampItem: TMenuItem;
    PopupLine: TMenuItem;
    PopupWrapItem: TMenuItem;
    ResultLabel: TLabel;
    NotesMemo: TMemo;
    TickLabel: TLabel;
    Ticker: TTimer;
    OpenDialog: TOpenDialog;
    SaveDialog: TSaveDialog;
    FolderDialog: TSelectDirectoryDialog;
    ColourDialog: TColorDialog;
    FontDialog: TFontDialog;
    FindDialog: TFindDialog;
    ReplaceDialog: TReplaceDialog;
    procedure FormShow(Sender: TObject);
    procedure NewItemClick(Sender: TObject);
    procedure OpenItemClick(Sender: TObject);
    procedure SaveItemClick(Sender: TObject);
    procedure FolderItemClick(Sender: TObject);
    procedure RecentMenuClick(Sender: TObject);
    procedure RecentItemClick(Sender: TObject);
    procedure ExitItemClick(Sender: TObject);
    procedure WrapItemClick(Sender: TObject);
    procedure BoldItemClick(Sender: TObject);
    procedure SizeItemClick(Sender: TObject);
    procedure FontItemClick(Sender: TObject);
    procedure ColourItemClick(Sender: TObject);
    procedure FindItemClick(Sender: TObject);
    procedure FindDialogFind(Sender: TObject);
    procedure ReplaceItemClick(Sender: TObject);
    procedure ReplaceDialogReplace(Sender: TObject);
    procedure FindDialogClose(Sender: TObject);
    procedure AboutItemClick(Sender: TObject);
    procedure MemoMenuPopup(Sender: TObject);
    procedure MemoMenuClose(Sender: TObject);
    procedure ClearItemClick(Sender: TObject);
    procedure StampItemClick(Sender: TObject);
    procedure TickerTimer(Sender: TObject);
  private
    FTicks: Integer;
    procedure Tell(const What: string);
    procedure Report(const What: string);
    procedure TellPlace(const Title: string; Control: TControl);
    function FindInMemo(Dialog: TFindDialog): Boolean;
  end;

var
  MenusForm: TMenusForm;

implementation

{$R *.lfm}

{ TMenusForm }

procedure TMenusForm.Tell(const What: string);
begin
  WriteLn('lclmenus: ', What);
  Flush(Output);
end;

procedure TMenusForm.Report(const What: string);
begin
  ResultLabel.Caption := What;
  Tell(What);
end;

{ Where a control is on the screen, for tests that point at it. }
procedure TMenusForm.TellPlace(const Title: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Tell(Format('place %s %d %d %d %d', [Title, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

procedure TMenusForm.FormShow(Sender: TObject);
begin
  Tell('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  { The menu bar lies just above the client area. }
  TellPlace('client', Self);
  TellPlace('memo', NotesMemo);
  TellPlace('result', ResultLabel);
end;

procedure TMenusForm.NewItemClick(Sender: TObject);
begin
  NotesMemo.Lines.Clear;
  Report('new');
end;

procedure TMenusForm.OpenItemClick(Sender: TObject);
var
  Index: Integer;
  Names: string;
begin
  if OpenDialog.Execute then
  begin
    Names := '';
    for Index := 0 to OpenDialog.Files.Count - 1 do
      Names := Names + ' ' + OpenDialog.Files[Index];
    Report('open' + Names + ' filter ' + IntToStr(OpenDialog.FilterIndex));
  end
  else
    Report('open cancelled');
end;

procedure TMenusForm.SaveItemClick(Sender: TObject);
begin
  if SaveDialog.Execute then
    Report('save ' + SaveDialog.FileName)
  else
    Report('save cancelled');
end;

procedure TMenusForm.FolderItemClick(Sender: TObject);
begin
  if FolderDialog.Execute then
    Report('folder ' + FolderDialog.FileName)
  else
    Report('folder cancelled');
end;

procedure TMenusForm.RecentMenuClick(Sender: TObject);
var
  Index: Integer;
  Item: TMenuItem;
begin
  { Filled as it opens. }
  RecentMenu.Clear;
  for Index := 1 to 3 do
  begin
    Item := TMenuItem.Create(Self);
    Item.Caption := '&' + IntToStr(Index) + ' notes' + IntToStr(Index) + '.txt';
    Item.Tag := Index;
    Item.OnClick := @RecentItemClick;
    RecentMenu.Add(Item);
  end;
  Tell('recent filled');
end;

procedure TMenusForm.RecentItemClick(Sender: TObject);
begin
  Report('recent ' + IntToStr(TMenuItem(Sender).Tag));
end;

procedure TMenusForm.ExitItemClick(Sender: TObject);
begin
  Tell('exit');
  Close;
end;

procedure TMenusForm.WrapItemClick(Sender: TObject);
begin
  WrapItem.Checked := not WrapItem.Checked;
  PopupWrapItem.Checked := WrapItem.Checked;
  NotesMemo.WordWrap := WrapItem.Checked;
  Report('wrap ' + BoolToStr(WrapItem.Checked, True));
end;

procedure TMenusForm.BoldItemClick(Sender: TObject);
begin
  BoldItem.Checked := not BoldItem.Checked;
  if BoldItem.Checked then
    ResultLabel.Font.Style := [fsBold]
  else
    ResultLabel.Font.Style := [];
  Report('bold ' + BoolToStr(BoldItem.Checked, True));
end;

procedure TMenusForm.SizeItemClick(Sender: TObject);
begin
  TMenuItem(Sender).Checked := True;
  ResultLabel.Font.Size := TMenuItem(Sender).Tag;
  Report('size ' + StringReplace(TMenuItem(Sender).Caption, '&', '', []));
end;

procedure TMenusForm.FontItemClick(Sender: TObject);
var
  Styles: string;
begin
  FontDialog.Font := NotesMemo.Font;
  if FontDialog.Execute then
  begin
    NotesMemo.Font := FontDialog.Font;
    Styles := '';
    if fsBold in FontDialog.Font.Style then
      Styles := Styles + ' bold';
    if fsItalic in FontDialog.Font.Style then
      Styles := Styles + ' italic';
    if fsUnderline in FontDialog.Font.Style then
      Styles := Styles + ' underline';
    if fsStrikeOut in FontDialog.Font.Style then
      Styles := Styles + ' strikeout';
    Report('font ' + FontDialog.Font.Name + ' ' + IntToStr(FontDialog.Font.Size) + Styles);
  end
  else
    Report('font cancelled');
end;

procedure TMenusForm.ColourItemClick(Sender: TObject);
var
  Chosen: TColor;
begin
  if ColourDialog.Execute then
  begin
    NotesMemo.Color := ColourDialog.Color;
    Chosen := ColorToRGB(ColourDialog.Color);
    { As red, green and blue (TColor keeps blue in its high byte). }
    Report(Format('colour %.2X%.2X%.2X', [Red(Chosen), Green(Chosen), Blue(Chosen)]));
  end
  else
    Report('colour cancelled');
end;

procedure TMenusForm.FindItemClick(Sender: TObject);
begin
  FindDialog.Execute;
  Tell('find shown');
end;

{ Selects the next match of Dialog's text in the memo after the
  selection (before it, searching up), honouring match case and whole
  words; False if there is none. }
function TMenusForm.FindInMemo(Dialog: TFindDialog): Boolean;
var
  Haystack, Wanted: string;
  Start, Found, Index: Integer;

  function IsWordCharacter(Position: Integer): Boolean;
  begin
    Result := (Position >= 1) and (Position <= Length(Haystack)) and (Haystack[Position] in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  end;

  function Fits(Position: Integer): Boolean;
  begin
    Result := (Copy(Haystack, Position, Length(Wanted)) = Wanted) and (not (frWholeWord in Dialog.Options) or
      (not IsWordCharacter(Position - 1) and not IsWordCharacter(Position + Length(Wanted))));
  end;

begin
  Haystack := NotesMemo.Text;
  Wanted := Dialog.FindText;
  if not (frMatchCase in Dialog.Options) then
  begin
    Haystack := LowerCase(Haystack);
    Wanted := LowerCase(Wanted);
  end;
  Found := 0;
  if frDown in Dialog.Options then
  begin
    Start := NotesMemo.SelStart + NotesMemo.SelLength + 1;
    for Index := Start to Length(Haystack) - Length(Wanted) + 1 do
      if Fits(Index) then
      begin
        Found := Index;
        Break;
      end;
  end
  else
  begin
    Start := NotesMemo.SelStart;
    Index := Start - 1;
    while (Index >= 1) and (Found = 0) do
    begin
      if Fits(Index) then
        Found := Index;
      Dec(Index);
    end;
  end;
  Result := Found > 0;
  if Result then
  begin
    NotesMemo.SelStart := Found - 1;
    NotesMemo.SelLength := Length(Dialog.FindText);
  end;
end;

procedure TMenusForm.FindDialogFind(Sender: TObject);
var
  Dialog: TFindDialog;
  How: string;
begin
  Dialog := TFindDialog(Sender);
  How := '';
  if frMatchCase in Dialog.Options then
    How := How + ' case';
  if frWholeWord in Dialog.Options then
    How := How + ' word';
  if not (frDown in Dialog.Options) then
    How := How + ' up';
  if FindInMemo(Dialog) then
    Report('found ' + Dialog.FindText + ' at ' + IntToStr(NotesMemo.SelStart) + How)
  else
    Report('not found ' + Dialog.FindText + How);
end;

procedure TMenusForm.ReplaceItemClick(Sender: TObject);
begin
  ReplaceDialog.Execute;
  Tell('replace shown');
end;

procedure TMenusForm.ReplaceDialogReplace(Sender: TObject);
var
  Count: Integer;
begin
  if frReplaceAll in ReplaceDialog.Options then
  begin
    { From the top. }
    NotesMemo.SelStart := 0;
    NotesMemo.SelLength := 0;
    Count := 0;
    while FindInMemo(ReplaceDialog) do
    begin
      NotesMemo.SelText := ReplaceDialog.ReplaceText;
      Inc(Count);
    end;
    Report('replaced all ' + IntToStr(Count) + ' ' + ReplaceDialog.FindText + ' with ' + ReplaceDialog.ReplaceText);
    Exit;
  end;
  { Replace: the selection if it is a match, then on to the next one. }
  if SameText(NotesMemo.SelText, ReplaceDialog.FindText) then
  begin
    NotesMemo.SelText := ReplaceDialog.ReplaceText;
    Report('replaced ' + ReplaceDialog.FindText + ' with ' + ReplaceDialog.ReplaceText);
  end;
  FindInMemo(ReplaceDialog);
end;

procedure TMenusForm.FindDialogClose(Sender: TObject);
begin
  Tell(Copy(TComponent(Sender).Name, 1, Pos('Dialog', TComponent(Sender).Name) - 1) + ' closed');
end;

procedure TMenusForm.AboutItemClick(Sender: TObject);
begin
  Tell('about');
  MessageDlg('About lclmenus', 'An LCL program with FreePascalOS''s own menus and dialogs.', mtInformation,
    [mbOK], 0);
  Tell('about closed');
end;

procedure TMenusForm.MemoMenuPopup(Sender: TObject);
begin
  StampItem.Enabled := NotesMemo.Lines.Count < 20;
  Tell('popup');
end;

procedure TMenusForm.MemoMenuClose(Sender: TObject);
begin
  Tell('popup closed');
end;

procedure TMenusForm.ClearItemClick(Sender: TObject);
begin
  NotesMemo.Lines.Clear;
  Report('cleared');
end;

procedure TMenusForm.StampItemClick(Sender: TObject);
begin
  NotesMemo.Lines.Add('Stamp ' + IntToStr(FTicks));
  Report('stamp');
end;

procedure TMenusForm.TickerTimer(Sender: TObject);
begin
  Inc(FTicks);
  TickLabel.Caption := 'Ticks: ' + IntToStr(FTicks);
end;

end.
