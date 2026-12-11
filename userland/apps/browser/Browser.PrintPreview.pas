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
  File > Print Preview: the page as it prints, a page at a time, in a
  window of its own with Firefox's preview toolbar: Print..., Page
  Setup..., the first, previous, next and last page with "Page n of m",
  the scale, portrait or landscape, and Close. The view prints itself to
  a PDF with the session's settings (Browser.Printing); the preview
  shows that PDF's pages, drawn by libpdf, so it is what Print saves.
  Changing the scale, the orientation or the page setup prints again.
  Page Up and Page Down (or the arrows), Home and End go through the
  pages; Escape closes.
}
unit Browser.PrintPreview;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  WebView.Control;

procedure ShowPrintPreview(View: TWebView; Owner: TWindow);

implementation

uses
  SysUtils,
  Math,
  Windowing.Messages,
  Drawing.Colors,
  Drawing.Rectangles,
  Windowing.Protocol,
  Image.Model,
  Controls.Base,
  Controls.LayoutRules,
  Controls.Keys,
  Controls.Window,
  Controls.Panels,
  Controls.Labels,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.PictureBox,
  Controls.PictureGeometry,
  Pdf.Document,
  Pdf.Raster,
  Pdf.Renderer,
  WebView.PrintSettings,
  Browser.Application,
  Browser.Output,
  Browser.Printing;

const
  ToolbarHeight = 34;
  ScaleChoices: array[0..9] of Integer = (30, 50, 70, 80, 90, 100, 110, 125, 150, 200);
  BackdropColor = TColor($FF6E7378);

type
  TPrintPreviewWindow = class(TControlWindow)
  private
    FView: TWebView;
    FTitle: string;
    FDocument: TPdfDocument;
    FPdf: TBytes;
    FPageIndex: Integer;
    FWaiting: Boolean;
    FToolbar: TPanel;
    FPicture: TPictureBox;
    FPageLabel: TLabel;
    FScale: TComboBox;
    FPortrait, FLandscape: TRadioButton;
    FFirst, FPrevious, FNext, FLast: TButton;
    function AddButton(const Text, Hint: string; Handler: TControlEvent): TButton;
    procedure PrintAgain;
    procedure Printed(View: TWebView; const Pdf: TBytes; PageCount: Integer);
    procedure ShowPage(Index: Integer);
    procedure UpdateToolbar;
    procedure PrintClicked(Sender: TControl);
    procedure PageSetupClicked(Sender: TControl);
    procedure FirstClicked(Sender: TControl);
    procedure PreviousClicked(Sender: TControl);
    procedure NextClicked(Sender: TControl);
    procedure LastClicked(Sender: TControl);
    procedure ScaleChosen(Sender: TControl);
    procedure OrientationClicked(Sender: TControl);
    procedure CloseClicked(Sender: TControl);
    procedure PageKey(Sender: TControlWindow);
    procedure ViewGone(View: TWebView);
  protected
    procedure CloseRequested; override;
    procedure Resized; override;
  public
    constructor CreateFor(View: TWebView; OwnerWindow: TWindow);
    destructor Destroy; override;
  end;

function TPrintPreviewWindow.AddButton(const Text, Hint: string; Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(FToolbar);
  Result.Text := Text;
  Result.Hint := Hint;
  Result.AutoSize := True;
  Result.Align := AlignLeft;
  Result.Margins := MakeSpacing(3, 5, 3, 5);
  Result.OnClick := Handler;
end;

function AddSeparatorTo(Parent: TControl): TControl;
begin
  Result := TPanel.Create(Parent);
  TPanel(Result).Edge := PanelFlat;
  Result.SetBounds(0, 0, 10, 10);
  Result.Align := AlignLeft;
end;

constructor TPrintPreviewWindow.CreateFor(View: TWebView; OwnerWindow: TWindow);
var
  Button: TButton;
  Caption: TLabel;
  Index: Integer;
begin
  inherited Create('Print Preview - ' + View.Title, 60, 30, 1000, 720, WindowFramed or WindowResizable, nil);
  IconName := 'app-web-browser';
  FView := View;
  AddPrintViewWatcher(@ViewGone);
  FTitle := View.Title;
  if FTitle = '' then
    FTitle := View.Url;
  FToolbar := TPanel.Create(Root);
  FToolbar.Edge := PanelRaised;
  FToolbar.SetBounds(0, 0, 1000, ToolbarHeight);
  FToolbar.Align := AlignTop;
  AddButton('&Print...', 'Print this page (save it as a PDF)', @PrintClicked);
  AddButton('Page Set&up...', 'Paper, margins, headers and footers', @PageSetupClicked);
  AddSeparatorTo(FToolbar);
  FFirst := AddButton('|<', 'First page (Home)', @FirstClicked);
  FPrevious := AddButton('<', 'Previous page (Page Up)', @PreviousClicked);
  FPageLabel := TLabel.Create(FToolbar);
  FPageLabel.Text := 'Page: -';
  FPageLabel.SetBounds(0, 0, 110, 20);
  FPageLabel.Align := AlignLeft;
  FPageLabel.Margins := MakeSpacing(6, 9, 6, 5);
  FNext := AddButton('>', 'Next page (Page Down)', @NextClicked);
  FLast := AddButton('>|', 'Last page (End)', @LastClicked);
  for Button in [FFirst, FPrevious, FNext, FLast] do
  begin
    Button.AutoSize := False;
    Button.SetBounds(0, 0, 34, 24);
  end;
  AddSeparatorTo(FToolbar);
  Caption := TLabel.Create(FToolbar);
  Caption.Text := '&Scale:';
  Caption.AutoSize := True;
  Caption.Align := AlignLeft;
  Caption.Margins := MakeSpacing(4, 9, 4, 5);
  FScale := TComboBox.Create(FToolbar);
  for Index := 0 to High(ScaleChoices) do
    FScale.Items.Add(IntToStr(ScaleChoices[Index]) + '%');
  FScale.SetBounds(0, 0, 76, 22);
  FScale.Align := AlignLeft;
  FScale.Margins := MakeSpacing(2, 6, 4, 6);
  FScale.ItemIndex := 5;
  for Index := 0 to High(ScaleChoices) do
    if ScaleChoices[Index] = BrowserPrintSettings.Scale then
      FScale.ItemIndex := Index;
  FScale.OnChange := @ScaleChosen;
  AddSeparatorTo(FToolbar);
  FPortrait := TRadioButton.Create(FToolbar);
  FPortrait.Text := 'P&ortrait';
  FPortrait.SetBounds(0, 0, 84, 20);
  FPortrait.Align := AlignLeft;
  FPortrait.Margins := MakeSpacing(4, 7, 2, 7);
  FLandscape := TRadioButton.Create(FToolbar);
  FLandscape.Text := '&Landscape';
  FLandscape.SetBounds(0, 0, 100, 20);
  FLandscape.Align := AlignLeft;
  FLandscape.Margins := MakeSpacing(2, 7, 4, 7);
  FPortrait.Checked := not BrowserPrintSettings.Landscape;
  FLandscape.Checked := BrowserPrintSettings.Landscape;
  FPortrait.OnClick := @OrientationClicked;
  FLandscape.OnClick := @OrientationClicked;
  AddSeparatorTo(FToolbar);
  AddButton('&Close', 'Close the preview (Esc)', @CloseClicked);
  FPicture := TPictureBox.Create(Root);
  FPicture.Align := AlignClient;
  FPicture.Color := BackdropColor;
  FPicture.SizeMode := PictureSizeZoom;
  AddAccelerator(KeyPageDown, 0, @PageKey);
  AddAccelerator(KeyPageUp, 0, @PageKey);
  AddAccelerator(KeyHome, 0, @PageKey);
  AddAccelerator(KeyEnd, 0, @PageKey);
  AddAccelerator(KeyEscape, 0, @PageKey);
  FDocument := nil;
  UpdateToolbar;
  PrintAgain;
end;

destructor TPrintPreviewWindow.Destroy;
begin
  RemovePrintViewWatcher(@ViewGone);
  ForgetPdfRequests(Self);
  FDocument.Free;
  inherited Destroy;
end;

{ The previewed tab closed: so does the preview. }
procedure TPrintPreviewWindow.ViewGone(View: TWebView);
begin
  if (View = FView) and (FView <> nil) then
    CloseRequested;
end;

procedure TPrintPreviewWindow.CloseRequested;
begin
  RemovePrintViewWatcher(@ViewGone);
  ForgetPdfRequests(Self);
  FView := nil;
  Hide;
  PostMessage(BrowserApp, MessageCloseWindowLater, PtrInt(Self));
end;

procedure TPrintPreviewWindow.Resized;
begin
  inherited Resized;
  if FDocument <> nil then
    ShowPage(FPageIndex);
end;

procedure TPrintPreviewWindow.PrintAgain;
var
  Settings: TPrintSettings;
begin
  if (FView = nil) or FWaiting then
    Exit;
  Settings := BrowserPrintSettings;
  { The preview shows every page. }
  Settings.FirstPage := 0;
  Settings.LastPage := 0;
  FWaiting := True;
  FPageLabel.Text := 'Page: ...';
  RequestPdf(FView, Settings, @Printed);
end;

procedure TPrintPreviewWindow.Printed(View: TWebView; const Pdf: TBytes; PageCount: Integer);
var
  Document: TPdfDocument;
begin
  FWaiting := False;
  FreeAndNil(FDocument);
  FPdf := Pdf;
  Document := TPdfDocument.Create;
  if (Length(FPdf) > 0) and (Document.OpenData(FPdf) = OpenSucceeded) and (Document.PageCount > 0) then
    FDocument := Document
  else
    Document.Free;
  FPageIndex := Max(0, Min(FPageIndex, PageCount - 1));
  if FDocument <> nil then
  begin
    Say('print preview ' + IntToStr(FDocument.PageCount) + ' pages');
    ShowPage(FPageIndex);
  end
  else
  begin
    FPicture.Clear;
    UpdateToolbar;
  end;
end;

procedure TPrintPreviewWindow.ShowPage(Index: Integer);
var
  PageWidth, PageHeight, RenderScale: Double;
  Box: TRectangle;
  BoxWidth, BoxHeight: LongInt;
  Raster: TPdfRaster;
  Image: TImage;
begin
  if FDocument = nil then
    Exit;
  FPageIndex := Max(0, Min(Index, FDocument.PageCount - 1));
  PageDisplaySize(FDocument.Pages[FPageIndex], 0, PageWidth, PageHeight);
  { Drawn about as big as the box shows it (a little more for a sharp
    page), the picture box fitting it in. }
  Box := FPicture.Bounds;
  BoxWidth := Box.Right - Box.Left;
  BoxHeight := Box.Bottom - Box.Top;
  RenderScale := 1.5;
  if (PageWidth > 0) and (PageHeight > 0) and (BoxHeight > 40) then
    RenderScale := EnsureRange(Min((BoxHeight - 24) / PageHeight, (BoxWidth - 24) / PageWidth) * 1.25, 0.5, 3);
  Raster := RenderPageToRaster(FDocument, FDocument.Pages[FPageIndex], RenderScale, 0);
  if Raster <> nil then
  try
    Image := TImage.Create(Raster.Width, Raster.Height);
    Move(Raster.Pixels[0], Image.Pixels^, Int64(Raster.Width) * Raster.Height * 4);
    FPicture.TakeImage(Image);
  finally
    Raster.Free;
  end;
  UpdateToolbar;
end;

procedure TPrintPreviewWindow.UpdateToolbar;
var
  Count: Integer;
begin
  Count := 0;
  if FDocument <> nil then
    Count := FDocument.PageCount;
  if Count > 0 then
    FPageLabel.Text := 'Page: ' + IntToStr(FPageIndex + 1) + ' of ' + IntToStr(Count)
  else if not FWaiting then
    FPageLabel.Text := 'Page: -';
  FFirst.Enabled := FPageIndex > 0;
  FPrevious.Enabled := FPageIndex > 0;
  FNext.Enabled := FPageIndex < Count - 1;
  FLast.Enabled := FPageIndex < Count - 1;
end;

procedure TPrintPreviewWindow.PrintClicked(Sender: TControl);
begin
  if FView <> nil then
    PrintView(FView, Self);
end;

procedure TPrintPreviewWindow.PageSetupClicked(Sender: TControl);
begin
  ShowPageSetup(Self);
  FPortrait.Checked := not BrowserPrintSettings.Landscape;
  FLandscape.Checked := BrowserPrintSettings.Landscape;
  PrintAgain;
end;

procedure TPrintPreviewWindow.FirstClicked(Sender: TControl);
begin
  ShowPage(0);
end;

procedure TPrintPreviewWindow.PreviousClicked(Sender: TControl);
begin
  ShowPage(FPageIndex - 1);
end;

procedure TPrintPreviewWindow.NextClicked(Sender: TControl);
begin
  ShowPage(FPageIndex + 1);
end;

procedure TPrintPreviewWindow.LastClicked(Sender: TControl);
begin
  if FDocument <> nil then
    ShowPage(FDocument.PageCount - 1);
end;

procedure TPrintPreviewWindow.ScaleChosen(Sender: TControl);
begin
  if (FScale.ItemIndex < 0) or (ScaleChoices[FScale.ItemIndex] = BrowserPrintSettings.Scale) then
    Exit;
  BrowserPrintSettings.Scale := ScaleChoices[FScale.ItemIndex];
  PrintAgain;
end;

procedure TPrintPreviewWindow.OrientationClicked(Sender: TControl);
begin
  if FLandscape.Checked = BrowserPrintSettings.Landscape then
    Exit;
  BrowserPrintSettings.Landscape := FLandscape.Checked;
  PrintAgain;
end;

procedure TPrintPreviewWindow.CloseClicked(Sender: TControl);
begin
  CloseRequested;
end;

procedure TPrintPreviewWindow.PageKey(Sender: TControlWindow);
begin
  case LastAcceleratorCode of
    KeyPageDown: NextClicked(nil);
    KeyPageUp: PreviousClicked(nil);
    KeyHome: FirstClicked(nil);
    KeyEnd: LastClicked(nil);
    KeyEscape: CloseRequested;
  end;
end;

procedure ShowPrintPreview(View: TWebView; Owner: TWindow);
var
  Window: TPrintPreviewWindow;
begin
  Window := TPrintPreviewWindow.CreateFor(View, Owner);
  Window.Show;
end;

end.
