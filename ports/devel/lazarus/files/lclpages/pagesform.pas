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
    tray click                   the tray icon was clicked
    images N                     the image list (rows and tabs) has N pictures
    sortarrow COLUMN             the list view's header shows the sort arrow there
    panel drawn INDEX            an owner-drawn status panel was drawn (once)
    drawitem INDEX               an owner-drawn list view row was drawn (once each)
    ticks N                      the manual track bar has N ticks of its own }
unit PagesForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, ComCtrls, ExtCtrls, Calendar, StdCtrls, LCLType;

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
    FImages: TImageList;
    FDrawn: TListView;
    FTicks: TTrackBar;
    FPanelTold: Boolean;
    FRowsTold: array[0..5] of Boolean;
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
    procedure MakeImages;
    procedure StatusDrawPanel(StatusBar: TStatusBar; Panel: TStatusPanel; const Rect: TRect);
    procedure DrawnDrawItem(Sender: TCustomListView; AItem: TListItem; ARect: TRect; AState: TOwnerDrawState);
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
  MakeImages;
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
  FStatus.Panels.Add.Width := 120;
  FStatus.Panels[2].Style := psOwnerDraw;
  FStatus.OnDrawPanel := @StatusDrawPanel;

  FPages := TPageControl.Create(Self);
  FPages.Parent := Self;
  FPages.Align := alClient;
  FPages.BorderSpacing.Around := 6;
  FPages.Images := FImages;

  Page := FPages.AddTabSheet;
  Page.Caption := 'List';
  Page.ImageIndex := 0;
  FList := TListView.Create(Self);
  FList.Parent := Page;
  FList.Align := alClient;
  FList.BorderSpacing.Around := 6;
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.Checkboxes := True;
  FList.SortType := stText;
  FList.SmallImages := FImages;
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
    Item.ImageIndex := Index mod 3;
  end;
  { The header's arrow on the column the rows are sorted by. }
  FList.Columns[0].SortIndicator := siAscending;
  FList.OnSelectItem := @ListSelected;
  FList.OnColumnClick := @ListColumnClicked;
  FList.OnItemChecked := @ListItemChecked;

  Page := FPages.AddTabSheet;
  Page.Caption := 'Tree';
  Page.ImageIndex := 1;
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
  Page.ImageIndex := 2;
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
  { A track bar with ticks of its own only. }
  FTicks := TTrackBar.Create(Self);
  FTicks.Parent := Page;
  FTicks.SetBounds(12, 150, 260, 36);
  FTicks.Max := 100;
  FTicks.TickStyle := tsManual;

  { Rows the program draws itself. }
  Page := FPages.AddTabSheet;
  Page.Caption := 'Drawn';
  FDrawn := TListView.Create(Self);
  FDrawn.Parent := Page;
  FDrawn.Align := alClient;
  FDrawn.BorderSpacing.Around := 6;
  FDrawn.ViewStyle := vsReport;
  FDrawn.ReadOnly := True;
  FDrawn.OwnerDraw := True;
  FDrawn.Columns.Add.Caption := 'Swatch';
  FDrawn.Columns[0].Width := 300;
  for Index := 0 to High(Fruits) do
    FDrawn.Items.Add.Caption := Fruits[Index];
  FDrawn.OnDrawItem := @DrawnDrawItem;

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
  Tell('images ' + IntToStr(FImages.Count));
  if FList.Columns[0].SortIndicator = siAscending then
    Tell('sortarrow 0');
  { Ticks reach only a track bar that has its handle (on every widget
    set). }
  FTicks.HandleNeeded;
  FTicks.SetTick(5);
  FTicks.SetTick(20);
  FTicks.SetTick(45);
  FTicks.SetTick(80);
  Tell('ticks 4');
end;

{ Three 16x16 discs (red, yellow, green) for the rows and the tabs. }
procedure TPagesForm.MakeImages;
const
  Colours: array[0..2] of TColor = (clRed, clYellow, clLime);
var
  Index: Integer;
  Picture: TBitmap;
begin
  FImages := TImageList.Create(Self);
  FImages.Width := 16;
  FImages.Height := 16;
  for Index := 0 to High(Colours) do
  begin
    Picture := TBitmap.Create;
    try
      Picture.SetSize(16, 16);
      Picture.Canvas.Brush.Color := clWhite;
      Picture.Canvas.FillRect(0, 0, 16, 16);
      Picture.Canvas.Brush.Color := Colours[Index];
      Picture.Canvas.Pen.Color := clBlack;
      Picture.Canvas.Ellipse(1, 1, 15, 15);
      FImages.Add(Picture, nil);
    finally
      Picture.Free;
    end;
  end;
end;

procedure TPagesForm.StatusDrawPanel(StatusBar: TStatusBar; Panel: TStatusPanel; const Rect: TRect);
begin
  with StatusBar.Canvas do
  begin
    Brush.Color := clTeal;
    FillRect(Types.Rect(Rect.Left + 2, Rect.Top + 3, Rect.Left + 14, Rect.Bottom - 3));
    Brush.Style := bsClear;
    Font.Color := clTeal;
    TextOut(Rect.Left + 18, Rect.Top + 2, 'drawn');
  end;
  if not FPanelTold then
  begin
    FPanelTold := True;
    Tell('panel drawn ' + IntToStr(Panel.Index));
  end;
end;

procedure TPagesForm.DrawnDrawItem(Sender: TCustomListView; AItem: TListItem; ARect: TRect;
  AState: TOwnerDrawState);
const
  Colours: array[0..5] of TColor = (clRed, clYellow, clMaroon, clPurple, clBlack, clGreen);
begin
  with Sender.Canvas do
  begin
    if odSelected in AState then
      Brush.Color := clHighlight
    else
      Brush.Color := clWindow;
    FillRect(ARect);
    Brush.Color := Colours[AItem.Index mod 6];
    FillRect(Types.Rect(ARect.Left + 4, ARect.Top + 3, ARect.Left + 40, ARect.Bottom - 3));
    Brush.Style := bsClear;
    if odSelected in AState then
      Font.Color := clHighlightText
    else
      Font.Color := clWindowText;
    TextOut(ARect.Left + 48, ARect.Top + 2, AItem.Caption);
  end;
  if (AItem.Index <= High(FRowsTold)) and not FRowsTold[AItem.Index] then
  begin
    FRowsTold[AItem.Index] := True;
    Tell('drawitem ' + IntToStr(AItem.Index));
  end;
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
