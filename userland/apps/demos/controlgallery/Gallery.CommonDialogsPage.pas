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
  The Common dialogs page: choose a colour, choose a font, set up the
  page (Letter, portrait, at first), print (a document of nine pages,
  with a selection, a current page and Find Printer), choose a printer,
  set a printer's preferences, find a printer, and find and replace
  (modal here; the Multi-line text page has them modeless over its
  text). The dialogs' controls are placed (Gallery.DialogPlaces) as
  they show.

  It prints:

    color RRGGBB          the colour dialog's choice
    font TENTHS WEIGHT    the font dialog's choice (tenths of a point,
                          bold or regular)
    page-setup PAPER ORIENTATION TOP RIGHT BOTTOM LEFT
                          the page setup's choice (margins in points)
    print PRINTER PAGES COPIES COLLATE FILE
                          the print dialog's choice: the printer, the
                          pages printed in order ("1,2,3"), copies,
                          collated or not, printed to a file or not
    printer NAME          the printer chosen (or found)
    preferences COPIES    the printer preferences' choice
    find TEXT             Find Next in the find or replace dialog
    replace TEXT WITH     Replace (replace-all: Replace All)
    closed find|replace   the dialog was closed
    cancelled NAME        a dialog was cancelled
    place NAME X Y        color-button, font-button, page-setup-button,
                          print-button
}
unit Gallery.CommonDialogsPage;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Controls.Base,
  Controls.Buttons,
  Configuration.PageSetup,
  Configuration.Printers,
  Controls.FindDialog,
  Gallery.DialogPlaces,
  Gallery.PageBase;

type
  TCommonDialogsPage = class(TGalleryPage)
  private
    FPlaces: TDialogPlaces;
    FPage: TPageSetup;
    FJob: TPrintJobSettings;
    FColor: TColor;
    FPointTenths: LongWord;
    FBold: Boolean;
    FColorButton: TButton;
    FFontButton: TButton;
    FPageSetupButton: TButton;
    FPrintButton: TButton;
    function AddDialogButton(const Caption, ButtonHint: string; Column, Row: LongInt;
      Handler: TControlEvent): TButton;
    procedure ColorClicked(Sender: TControl);
    procedure FontClicked(Sender: TControl);
    procedure PageSetupClicked(Sender: TControl);
    procedure PrintClicked(Sender: TControl);
    procedure PrinterClicked(Sender: TControl);
    procedure PreferencesClicked(Sender: TControl);
    procedure FindPrinterClicked(Sender: TControl);
    procedure FindClicked(Sender: TControl);
    procedure ReplaceClicked(Sender: TControl);
    procedure DialogFindNext(Dialog: TFindDialog);
    procedure DialogReplace(Dialog: TFindDialog);
    procedure DialogReplaceAll(Dialog: TFindDialog);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Controls.Dialogs,
  Controls.ColorDialog,
  Controls.FontDialog,
  Configuration.PaperSizes,
  Configuration.PageRanges,
  Controls.PageSetupDialog,
  Controls.PrintDialog,
  Controls.PrinterChoice,
  Controls.PrinterPreferences,
  Controls.FindPrinterDialog;

const
  ButtonWidth = 160;
  GalleryPageCount = 9;

procedure TCommonDialogsPage.Build;
begin
  FPlaces := TDialogPlaces.Create;
  FPage := DefaultPageSetup(UnitsInches);
  FJob := DefaultPrintJobSettings(FPage);
  FColor := $FF336699;
  FPointTenths := 90;
  FColorButton := AddDialogButton('&Colour...', 'The colour dialog', 0, 0, @ColorClicked);
  FFontButton := AddDialogButton('&Font...', 'The font dialog', 0, 1, @FontClicked);
  FPageSetupButton := AddDialogButton('Page Set&up...', 'The page setup dialog', 0, 2, @PageSetupClicked);
  FPrintButton := AddDialogButton('&Print...', 'The print dialog, for nine pages', 0, 3, @PrintClicked);
  AddDialogButton('Choose a p&rinter...', 'The printer choice', 1, 0, @PrinterClicked);
  AddDialogButton('Printer pr&eferences...', 'The default printer''s preferences', 1, 1, @PreferencesClicked);
  AddDialogButton('Fin&d a printer...', 'The find printer dialog', 1, 2, @FindPrinterClicked);
  AddDialogButton('F&ind...', 'The find dialog', 2, 0, @FindClicked);
  AddDialogButton('Repl&ace...', 'The replace dialog', 2, 1, @ReplaceClicked);
end;

destructor TCommonDialogsPage.Destroy;
begin
  FPlaces.Free;
  inherited Destroy;
end;

function TCommonDialogsPage.AddDialogButton(const Caption, ButtonHint: string; Column, Row: LongInt;
  Handler: TControlEvent): TButton;
begin
  Result := AddCommand(Self, Caption, PageMargin + Column * (ButtonWidth + 16), PageMargin + Row * 32,
    ButtonWidth, Handler);
  Result.Hint := ButtonHint;
end;

procedure TCommonDialogsPage.ColorClicked(Sender: TControl);
var
  Dialog: TColorDialog;
begin
  Dialog := TColorDialog.CreateColorDialog('Colour', FColor);
  try
    Dialog.OnShowing := @FPlaces.ColorDialogShowing;
    if Dialog.Execute then
    begin
      FColor := Dialog.Color;
      Log('color ' + IntToHex(FColor and $FFFFFF, 6));
    end
    else
      Log('cancelled color');
  finally
    Dialog.Free;
  end;
end;

procedure TCommonDialogsPage.FontClicked(Sender: TControl);
const
  Weights: array[Boolean] of string = ('regular', 'bold');
var
  Dialog: TFontDialog;
begin
  Dialog := TFontDialog.CreateFontDialog('Font', FPointTenths, FBold);
  try
    Dialog.OnShowing := @FPlaces.FontDialogShowing;
    if Dialog.Execute then
    begin
      FPointTenths := Dialog.PointTenths;
      FBold := Dialog.Bold;
      Log('font ' + IntToStr(FPointTenths) + ' ' + Weights[FBold]);
    end
    else
      Log('cancelled font');
  finally
    Dialog.Free;
  end;
end;

procedure TCommonDialogsPage.PageSetupClicked(Sender: TControl);
const
  Orientations: array[Boolean] of string = ('portrait', 'landscape');
var
  Dialog: TPageSetupDialog;
begin
  Dialog := TPageSetupDialog.CreatePageSetupDialog('Page Setup', FPage, [PageSetupHeaderFooter], Context.Window);
  try
    Dialog.OnShowing := @FPlaces.PageSetupShowing;
    if Dialog.Execute then
    begin
      FPage := Dialog.Setup;
      Log(Format('page-setup %s %s %d %d %d %d', [PaperSettingNames[FPage.Paper], Orientations[FPage.Landscape],
        Round(FPage.Margins.Top), Round(FPage.Margins.Right), Round(FPage.Margins.Bottom),
        Round(FPage.Margins.Left)]));
    end
    else
      Log('cancelled page-setup');
  finally
    Dialog.Free;
  end;
end;

procedure TCommonDialogsPage.PrintClicked(Sender: TControl);
const
  Answers: array[Boolean] of string = ('no', 'yes');
var
  Dialog: TPrintDialog;
  Job: TPrintJobSettings;
  Order: TPageNumbers;
  Pages: string;
  Index: LongInt;
begin
  Dialog := TPrintDialog.CreatePrintDialog('Print', DefaultPrintJobSettings(FPage),
    [PrintEnableSelection, PrintEnableCurrentPage, PrintShowFindPrinter], Context.Window);
  try
    Dialog.SetPageLimits(1, GalleryPageCount);
    Dialog.OnShowing := @FPlaces.PrintShowing;
    if Dialog.Execute then
    begin
      Job := Dialog.Job;
      Order := PagesToPrint(Job, GalleryPageCount, 1);
      Pages := '';
      for Index := 0 to High(Order) do
      begin
        if Pages <> '' then
          Pages := Pages + ',';
        Pages := Pages + IntToStr(Order[Index]);
      end;
      Log(Format('print %s %s %d %s %s', [StringReplace(Job.PrinterName, ' ', '-', [rfReplaceAll]), Pages,
        Job.Copies, Answers[Job.Collate], Answers[Job.PrintToFile]]));
    end
    else
      Log('cancelled print');
  finally
    Dialog.Free;
  end;
end;

procedure TCommonDialogsPage.PrinterClicked(Sender: TControl);
begin
  if ChoosePrinter(FJob, Context.Window) then
    Log('printer ' + FJob.PrinterName)
  else
    Log('cancelled printer');
end;

procedure TCommonDialogsPage.PreferencesClicked(Sender: TControl);
var
  Printer: TPrinterInfo;
begin
  { The built-in PDF printer is always first. }
  if not FindPrinter(FJob.PrinterName, Printer) then
    Printer := SystemPrinters[0];
  if EditPrinterPreferences(Printer, FJob, Context.Window) then
    Log('preferences ' + IntToStr(FJob.Copies))
  else
    Log('cancelled preferences');
end;

procedure TCommonDialogsPage.FindPrinterClicked(Sender: TControl);
var
  Name: string;
begin
  if FindPrinterByDialog(Context.Window, Name) then
    Log('printer ' + Name)
  else
    Log('cancelled find-printer');
end;

{ Modal: its buttons tell the page (nothing to search here) until it
  is closed. }
procedure TCommonDialogsPage.FindClicked(Sender: TControl);
var
  Dialog: TFindDialog;
begin
  Dialog := TFindDialog.CreateFindDialogWith('Find', False, Context.Window,
    DefaultFindDialogParts + [FindPartWrapAround, FindPartHelp]);
  try
    Dialog.OnFindNext := @DialogFindNext;
    Dialog.Execute;
    Log('closed find');
  finally
    Dialog.Free;
  end;
end;

procedure TCommonDialogsPage.ReplaceClicked(Sender: TControl);
var
  Dialog: TFindDialog;
begin
  Dialog := TFindDialog.CreateFindDialog('Replace', True, Context.Window);
  try
    Dialog.OnFindNext := @DialogFindNext;
    Dialog.OnReplace := @DialogReplace;
    Dialog.OnReplaceAll := @DialogReplaceAll;
    Dialog.Execute;
    Log('closed replace');
  finally
    Dialog.Free;
  end;
end;

procedure TCommonDialogsPage.DialogFindNext(Dialog: TFindDialog);
begin
  Log('find ' + Dialog.FindText);
end;

procedure TCommonDialogsPage.DialogReplace(Dialog: TFindDialog);
begin
  Log('replace ' + Dialog.FindText + ' ' + Dialog.ReplaceText);
end;

procedure TCommonDialogsPage.DialogReplaceAll(Dialog: TFindDialog);
begin
  Log('replace-all ' + Dialog.FindText + ' ' + Dialog.ReplaceText);
end;

procedure TCommonDialogsPage.TellPlaces;
begin
  TellMiddle('color-button', FColorButton);
  TellMiddle('font-button', FFontButton);
  TellMiddle('page-setup-button', FPageSetupButton);
  TellMiddle('print-button', FPrintButton);
end;

end.
