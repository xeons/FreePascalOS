{ The form of lclpages, built in code: a tool bar, a page control with
  a list view page, a tree view page and a page of values, and a status
  bar. Lines on the standard output ("lclpages: ..."):

    shown WxH                    the form is shown (client size)
    place NAME LEFT TOP W H      where a control is on the screen
    tab INDEX LEFT TOP W H       where a page's tab is on the screen
    page INDEX CAPTION           a page was chosen
    select CAPTION               a list view row was selected
    column INDEX                 a list view header was clicked (the LCL
                                 sorts the rows by it: AutoSort)
    check CAPTION TRUE|FALSE     a list view row's check box was toggled
    node TEXT                    a tree view node was selected
    track POSITION               the track bar moved (the progress bar follows)
    date YYYY-MM-DD              a date was picked in the calendar
    updown POSITION              the up-down was clicked
    tool CAPTION                 a tool button was clicked
    tray shown                   the tray icon was put in the notification area
    tray click                   the tray icon was clicked }
unit PagesForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, ComCtrls, ExtCtrls, Calendar, StdCtrls;

type

  { TPagesForm }

  TPagesForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
  private
    FTools: TToolBar;
    FStatus: TStatusBar;
    FPages: TPageControl;
    FList: TListView;
    FTree: TTreeView;
    FProgress: TProgressBar;
    FTrack: TTrackBar;
    FCalendar: TCalendar;
    FUpDown: TUpDown;
    FUpDownLabel: TLabel;
    FTray: TTrayIcon;
    procedure Tell(const What: string);
    procedure TellPlace(const What: string; Control: TControl);
    procedure PageChanged(Sender: TObject);
    procedure ListSelected(Sender: TObject; Item: TListItem; Selected: Boolean);
    procedure ListColumnClicked(Sender: TObject; Column: TListColumn);
    procedure ListItemChecked(Sender: TObject; Item: TListItem);
    procedure TreeChanged(Sender: TObject; Node: TTreeNode);
    procedure TrackChanged(Sender: TObject);
    procedure CalendarChanged(Sender: TObject);
    procedure UpDownClicked(Sender: TObject; Button: TUDBtnType);
    procedure ToolClicked(Sender: TObject);
    procedure TrayClicked(Sender: TObject);
  end;

var
  MainPagesForm: TPagesForm;

implementation

{$R *.lfm}

{ TPagesForm }

procedure TPagesForm.Tell(const What: string);
begin
  WriteLn('lclpages: ', What);
  Flush(Output);
end;

procedure TPagesForm.TellPlace(const What: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Tell(Format('place %s %d %d %d %d', [What, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

procedure TPagesForm.FormCreate(Sender: TObject);
const
  Fruits: array[0..5] of string = ('Apple', 'Banana', 'Cherry', 'Damson', 'Elderberry', 'Fig');
  Colours: array[0..5] of string = ('red', 'yellow', 'dark red', 'purple', 'black', 'green');
  Weights: array[0..5] of string = ('180', '120', '8', '20', '1', '50');
var
  Page: TTabSheet;
  Index: Integer;
  Column: TListColumn;
  Item: TListItem;
  Root, Branch: TTreeNode;
  Button: TToolButton;
  Picture: TBitmap;
begin
  FTools := TToolBar.Create(Self);
  FTools.Parent := Self;
  FTools.ShowCaptions := True;
  FTools.ButtonWidth := 64;
  for Index := 0 to 2 do
  begin
    Button := TToolButton.Create(FTools);
    Button.Parent := FTools;
    case Index of
      0: Button.Caption := 'New';
      1: Button.Caption := 'Open';
    else
      Button.Caption := 'Save';
    end;
    Button.OnClick := @ToolClicked;
  end;

  FStatus := TStatusBar.Create(Self);
  FStatus.Parent := Self;
  FStatus.SimplePanel := False;
  FStatus.Panels.Add.Width := 220;
  FStatus.Panels.Add.Width := 200;
  FStatus.Panels[0].Text := 'Ready';
  FStatus.Panels[1].Text := '6 fruits';

  FPages := TPageControl.Create(Self);
  FPages.Parent := Self;
  FPages.Align := alClient;
  FPages.BorderSpacing.Around := 6;

  Page := FPages.AddTabSheet;
  Page.Caption := 'List';
  FList := TListView.Create(Self);
  FList.Parent := Page;
  FList.Align := alClient;
  FList.BorderSpacing.Around := 6;
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.Checkboxes := True;
  FList.SortType := stText;
  Column := FList.Columns.Add;
  Column.Caption := 'Fruit';
  Column.Width := 160;
  Column := FList.Columns.Add;
  Column.Caption := 'Colour';
  Column.Width := 140;
  Column := FList.Columns.Add;
  Column.Caption := 'Grams';
  Column.Width := 80;
  Column.Alignment := taRightJustify;
  for Index := 0 to High(Fruits) do
  begin
    Item := FList.Items.Add;
    Item.Caption := Fruits[Index];
    Item.SubItems.Add(Colours[Index]);
    Item.SubItems.Add(Weights[Index]);
  end;
  FList.OnSelectItem := @ListSelected;
  FList.OnColumnClick := @ListColumnClicked;
  FList.OnItemChecked := @ListItemChecked;

  Page := FPages.AddTabSheet;
  Page.Caption := 'Tree';
  FTree := TTreeView.Create(Self);
  FTree.Parent := Page;
  FTree.Align := alClient;
  FTree.BorderSpacing.Around := 6;
  FTree.ReadOnly := True;
  Root := FTree.Items.Add(nil, 'Plants');
  Branch := FTree.Items.AddChild(Root, 'Trees');
  FTree.Items.AddChild(Branch, 'Oak');
  FTree.Items.AddChild(Branch, 'Birch');
  FTree.Items.AddChild(Branch, 'Pine');
  Branch := FTree.Items.AddChild(Root, 'Flowers');
  FTree.Items.AddChild(Branch, 'Rose');
  FTree.Items.AddChild(Branch, 'Tulip');
  Root.Expand(True);
  Root := FTree.Items.Add(nil, 'Animals');
  FTree.Items.AddChild(Root, 'Fox');
  FTree.Items.AddChild(Root, 'Owl');
  FTree.OnChange := @TreeChanged;

  Page := FPages.AddTabSheet;
  Page.Caption := 'Values';
  FTrack := TTrackBar.Create(Self);
  FTrack.Parent := Page;
  FTrack.SetBounds(12, 12, 260, 36);
  FTrack.Max := 100;
  FTrack.Frequency := 10;
  FTrack.Position := 30;
  FTrack.OnChange := @TrackChanged;
  FProgress := TProgressBar.Create(Self);
  FProgress.Parent := Page;
  FProgress.SetBounds(12, 60, 260, 20);
  FProgress.Max := 100;
  FProgress.Position := 30;
  FUpDown := TUpDown.Create(Self);
  FUpDown.Parent := Page;
  FUpDown.SetBounds(12, 96, 24, 40);
  FUpDown.Min := 0;
  FUpDown.Max := 10;
  FUpDown.Position := 5;
  FUpDown.OnClick := @UpDownClicked;
  FUpDownLabel := TLabel.Create(Self);
  FUpDownLabel.Parent := Page;
  FUpDownLabel.SetBounds(44, 108, 120, 20);
  FUpDownLabel.Caption := 'Count: 5';
  FCalendar := TCalendar.Create(Self);
  FCalendar.Parent := Page;
  FCalendar.SetBounds(290, 12, 250, 200);
  FCalendar.DateTime := EncodeDate(2026, 12, 2);
  FCalendar.OnChange := @CalendarChanged;

  FPages.PageIndex := 0;
  FPages.OnChange := @PageChanged;

  { A tray icon of the program's own picture: a green disc. }
  Picture := TBitmap.Create;
  try
    Picture.SetSize(32, 32);
    Picture.Canvas.Brush.Color := clWhite;
    Picture.Canvas.FillRect(0, 0, 32, 32);
    Picture.Canvas.Brush.Color := clGreen;
    Picture.Canvas.Pen.Color := clBlack;
    Picture.Canvas.Ellipse(2, 2, 30, 30);
    FTray := TTrayIcon.Create(Self);
    FTray.Icon.Assign(Picture);
  finally
    Picture.Free;
  end;
  FTray.Hint := 'lclpages';
  FTray.OnClick := @TrayClicked;
end;

procedure TPagesForm.FormShow(Sender: TObject);
var
  Index: Integer;
  Tab: TRect;
  TopLeft: TPoint;
begin
  Tell('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  TellPlace('pages', FPages);
  for Index := 0 to FPages.PageCount - 1 do
  begin
    Tab := FPages.TabRect(Index);
    TopLeft := FPages.ClientToScreen(Tab.TopLeft);
    Tell(Format('tab %d %d %d %d %d', [Index, TopLeft.X, TopLeft.Y, Tab.Right - Tab.Left, Tab.Bottom - Tab.Top]));
  end;
  TellPlace('list', FList);
  TellPlace('tools', FTools);
  for Index := 0 to FTools.ButtonCount - 1 do
    TellPlace('tool-' + LowerCase(FTools.Buttons[Index].Caption), FTools.Buttons[Index]);
  TellPlace('status', FStatus);
  FTray.Visible := True;
  Tell('tray shown');
end;

procedure TPagesForm.PageChanged(Sender: TObject);
begin
  Tell('page ' + IntToStr(FPages.PageIndex) + ' ' + FPages.ActivePage.Caption);
  { The controls of a page are placed once it shows. }
  case FPages.PageIndex of
    1: TellPlace('tree', FTree);
    2:
      begin
        TellPlace('track', FTrack);
        TellPlace('updown', FUpDown);
        TellPlace('calendar', FCalendar);
      end;
  end;
  FStatus.Panels[0].Text := 'Page: ' + FPages.ActivePage.Caption;
end;

procedure TPagesForm.ListSelected(Sender: TObject; Item: TListItem; Selected: Boolean);
begin
  if Selected then
  begin
    Tell('select ' + Item.Caption);
    FStatus.Panels[1].Text := Item.Caption + ' selected';
  end;
end;

procedure TPagesForm.ListColumnClicked(Sender: TObject; Column: TListColumn);
begin
  Tell('column ' + IntToStr(Column.Index));
end;

procedure TPagesForm.ListItemChecked(Sender: TObject; Item: TListItem);
begin
  Tell('check ' + Item.Caption + ' ' + BoolToStr(Item.Checked, True));
end;

procedure TPagesForm.TreeChanged(Sender: TObject; Node: TTreeNode);
begin
  if Node <> nil then
    Tell('node ' + Node.Text);
end;

procedure TPagesForm.TrackChanged(Sender: TObject);
begin
  FProgress.Position := FTrack.Position;
  Tell('track ' + IntToStr(FTrack.Position));
end;

procedure TPagesForm.CalendarChanged(Sender: TObject);
begin
  Tell('date ' + FormatDateTime('yyyy-mm-dd', FCalendar.DateTime));
end;

procedure TPagesForm.UpDownClicked(Sender: TObject; Button: TUDBtnType);
begin
  FUpDownLabel.Caption := 'Count: ' + IntToStr(FUpDown.Position);
  Tell('updown ' + IntToStr(FUpDown.Position));
end;

procedure TPagesForm.TrayClicked(Sender: TObject);
begin
  Tell('tray click');
end;

procedure TPagesForm.ToolClicked(Sender: TObject);
begin
  Tell('tool ' + TToolButton(Sender).Caption);
end;

end.
