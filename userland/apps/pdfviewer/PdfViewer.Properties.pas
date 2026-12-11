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
  The document's properties (File > Properties, Alt+Enter): a dialog
  listing the file, the information dictionary (title, author,
  subject, keywords, creator, producer, dates), the PDF version, the
  pages and the current page's size, the file's size, and whether it
  is encrypted, tagged, linearized and has a form.
}
unit PdfViewer.Properties;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Pdf.Document;

type
  TDocumentProperty = record
    Name: string;
    Value: string;
  end;
  TDocumentPropertyList = array of TDocumentProperty;

function DescribeDocument(Document: TPdfDocument; const Path: string; CurrentPage: LongInt): TDocumentPropertyList;
procedure ShowDocumentProperties(Owner: TWindow; Document: TPdfDocument; const Path: string; CurrentPage: LongInt);
{ "1.5 MiB", "312 KiB", "900 bytes". }
function FileSizeText(Size: Int64): string;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.ListView,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Pdf.Navigation,
  Pdf.Renderer,
  PdfViewer.Output;

const
  DialogWidth = 480;
  DialogHeight = 420;
  CloseResult = 1;
  YesNo: array[Boolean] of string = ('No', 'Yes');

function FileSizeText(Size: Int64): string;
begin
  if Size < 0 then
    Result := 'unknown'
  else if Size < 1024 then
    Result := IntToStr(Size) + ' bytes'
  else if Size < 1024 * 1024 then
    Result := IntToStr((Size + 512) div 1024) + ' KiB'
  else
    Result := Format('%d.%d MiB', [Size div (1024 * 1024), (Size mod (1024 * 1024)) * 10 div (1024 * 1024)]);
end;

procedure Add(var List: TDocumentPropertyList; const Name, Value: string);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)].Name := Name;
  List[High(List)].Value := Value;
end;

procedure AddIfAny(var List: TDocumentPropertyList; const Name, Value: string);
begin
  if Value <> '' then
    Add(List, Name, Value);
end;

{ "612 x 792 pt (215.9 x 279.4 mm)". }
function PageSizeText(Page: TPdfPage): string;
var
  Width, Height: Double;
begin
  PageDisplaySize(Page, 0, Width, Height);
  Result := Format('%.0f x %.0f pt (%.1f x %.1f mm)', [Width, Height, Width * 25.4 / 72, Height * 25.4 / 72]);
end;

function DescribeDocument(Document: TPdfDocument; const Path: string; CurrentPage: LongInt): TDocumentPropertyList;
var
  Facts: TPdfDocumentProperties;
  Page: TPdfPage;
begin
  Result := nil;
  Facts := DocumentProperties(Document);
  Add(Result, 'File', ExtractFileName(Path));
  Add(Result, 'Folder', ExtractFileDir(Path));
  AddIfAny(Result, 'Title', Facts.Title);
  AddIfAny(Result, 'Author', Facts.Author);
  AddIfAny(Result, 'Subject', Facts.Subject);
  AddIfAny(Result, 'Keywords', Facts.Keywords);
  AddIfAny(Result, 'Creator', Facts.Creator);
  AddIfAny(Result, 'Producer', Facts.Producer);
  { DocumentProperties gives the dates already readable. }
  AddIfAny(Result, 'Created', Facts.Created);
  AddIfAny(Result, 'Modified', Facts.Modified);
  AddIfAny(Result, 'PDF version', Facts.Version);
  Add(Result, 'Pages', IntToStr(Facts.PageCount));
  if (CurrentPage >= 0) and (CurrentPage < Document.PageCount) then
  begin
    Page := Document.Pages[CurrentPage];
    if Page <> nil then
      Add(Result, 'Page size', PageSizeText(Page));
  end;
  Add(Result, 'File size', FileSizeText(Facts.FileSize));
  Add(Result, 'Encrypted', YesNo[Facts.Encrypted]);
  Add(Result, 'Tagged', YesNo[Facts.Tagged]);
  Add(Result, 'Linearized', YesNo[Facts.Linearized]);
  Add(Result, 'Form', YesNo[Facts.HasForms]);
end;

procedure ShowDocumentProperties(Owner: TWindow; Document: TPdfDocument; const Path: string; CurrentPage: LongInt);
var
  Dialog: TDialog;
  List: TListView;
  Rows: TDocumentPropertyList;
  Index: LongInt;
begin
  if Document = nil then
    Exit;
  Rows := DescribeDocument(Document, Path, CurrentPage);
  Dialog := TDialog.CreateDialog(ExtractFileName(Path) + ' Properties', DialogWidth, DialogHeight, Owner);
  try
    List := TListView.Create(Dialog.Root);
    List.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin,
      DialogHeight - 3 * DialogMargin - DialogButtonHeight);
    List.Anchors := [akLeft, akTop, akRight, akBottom];
    List.AddColumn('Property', 130);
    List.AddColumn('Value', 290);
    List.SpringColumn := 1;
    for Index := 0 to High(Rows) do
      List.AddRow([Rows[Index].Name, Rows[Index].Value]);
    Dialog.AddButton('Close', CloseResult, DialogWidth - DialogMargin - 80, DialogHeight - DialogMargin -
      DialogButtonHeight, 80, DialogButtonHeight, True, True);
    Say('properties ' + IntToStr(Length(Rows)) + ' rows');
    Dialog.ShowModal;
  finally
    Dialog.Free;
  end;
end;

end.
