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
  The details of the record chosen in the list, under it: a band with
  the record's level and source and a Copy button, then every part of
  the record (Logging.Export's details: the times, the channel, the
  source and event, the process, its program, user and session, where
  it came from, the whole message and the fields) as text that can be
  selected. Copy puts all of it on the clipboard.
}
unit LogViewer.DetailsPane;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.Panels,
  Controls.Labels,
  Controls.Buttons,
  Controls.TextView,
  Sys.LogRecords;

type
  TDetailsPane = class(TPanel)
  private
    FBand: TPanel;
    FTitle: TLabel;
    FCopyButton: TButton;
    FText: TTextView;
    FShown: Boolean;
    procedure CopyClicked(Sender: TControl);
  public
    constructor Create(AParent: TControl); override;
    procedure ShowRecord(const LogRecord: TLogRecord);
    procedure ShowNothing;
    { The details' text on the clipboard. }
    procedure CopyToClipboard;
    property CopyButton: TButton read FCopyButton;
    property TextView: TTextView read FText;
  end;

implementation

uses
  Windowing.Fonts,
  Controls.Clipboard,
  Controls.LayoutRules,
  Logging.Export,
  Logging.TimeRanges;

const
  BandHeight = 30;

constructor TDetailsPane.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FBand := TPanel.Create(Self);
  FBand.SetBounds(0, 0, 0, BandHeight);
  FBand.Align := AlignTop;
  FCopyButton := TButton.Create(FBand);
  FCopyButton.Text := '&Copy';
  FCopyButton.Hint := 'Copy every part of the record';
  FCopyButton.SetBounds(0, 0, 80, 24);
  FCopyButton.Align := AlignRight;
  FCopyButton.Margins := MakeSpacing(4, 3, 6, 3);
  FCopyButton.OnClick := @CopyClicked;
  FTitle := TLabel.Create(FBand);
  FTitle.Align := AlignClient;
  FTitle.Margins := MakeSpacing(8, 7, 4, 3);
  FText := TTextView.Create(Self);
  FText.Align := AlignClient;
  FText.WordWrap := True;
  FText.SetFont(FontFamilyText, 90, False);
  FText.Hint := 'Every part of the record chosen';
  ShowNothing;
end;

procedure TDetailsPane.ShowRecord(const LogRecord: TLogRecord);
begin
  FShown := True;
  FTitle.Text := Format('%s - %s, event %d', [SeverityCaptions[LogRecord.Severity], LogRecord.Source,
    LogRecord.EventId]);
  FText.SetAllText(FormatRecordDetails(LogRecord, LocalOffsetAt(LogRecord.WallClockNanoseconds)));
  FCopyButton.Enabled := True;
end;

procedure TDetailsPane.ShowNothing;
begin
  FShown := False;
  FTitle.Text := 'No record chosen';
  FText.SetAllText('');
  FCopyButton.Enabled := False;
end;

procedure TDetailsPane.CopyToClipboard;
begin
  if FShown then
    SetClipboardText(FText.AllText);
end;

procedure TDetailsPane.CopyClicked(Sender: TControl);
begin
  CopyToClipboard;
end;

end.
