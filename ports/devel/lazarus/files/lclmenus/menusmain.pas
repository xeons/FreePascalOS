{ The form of lclmenus: a main menu with submenus, check and radio
  items, shortcuts, a disabled item, a right-justified Help menu and a
  dynamic Recent submenu filled in its OnClick; a pop-up menu on the
  memo; and an item for every common dialog, whose result shows in the
  label. A timer counts in the status line, also while a dialog is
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
begin
  FontDialog.Font := NotesMemo.Font;
  if FontDialog.Execute then
  begin
    NotesMemo.Font := FontDialog.Font;
    Report('font ' + FontDialog.Font.Name + ' ' + IntToStr(FontDialog.Font.Size));
  end
  else
    Report('font cancelled');
end;

procedure TMenusForm.ColourItemClick(Sender: TObject);
begin
  ColourDialog.Color := NotesMemo.Color;
  if ColourDialog.Execute then
  begin
    NotesMemo.Color := ColourDialog.Color;
    Report('colour ' + IntToHex(ColorToRGB(ColourDialog.Color), 6));
  end
  else
    Report('colour cancelled');
end;

procedure TMenusForm.FindItemClick(Sender: TObject);
begin
  FindDialog.Execute;
  Tell('find shown');
end;

procedure TMenusForm.FindDialogFind(Sender: TObject);
var
  Found: Integer;
begin
  Found := Pos(LowerCase(FindDialog.FindText), LowerCase(NotesMemo.Text));
  if Found > 0 then
  begin
    NotesMemo.SelStart := Found - 1;
    NotesMemo.SelLength := Length(FindDialog.FindText);
    Report('found ' + FindDialog.FindText + ' at ' + IntToStr(Found - 1));
  end
  else
    Report('not found ' + FindDialog.FindText);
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
