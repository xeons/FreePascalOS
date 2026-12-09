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
  File > Properties (Shift+F10): the file and its streams
  (MediaPlayer.MediaInfo) in a list, with a Close button.
}
unit MediaPlayer.PropertiesDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  MediaPlayer.Engine;

procedure ShowMediaProperties(Owner: TWindow; Engine: TPlaybackEngine);

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.ListView,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Media.Packets,
  Media.AudioCodecs,
  Media.VideoDecoders,
  MediaPlayer.MediaInfo,
  MediaPlayer.Output;

const
  DialogWidth = 460;
  DialogHeight = 400;
  CloseResult = 1;

function FileSizeOf(const Path: string): Int64;
var
  Search: TSearchRec;
begin
  Result := -1;
  if FindFirst(Path, faAnyFile, Search) = 0 then
  begin
    Result := Search.Size;
    FindClose(Search);
  end;
end;

procedure ShowMediaProperties(Owner: TWindow; Engine: TPlaybackEngine);
var
  Dialog: TDialog;
  List: TListView;
  Rows: TInfoRows;
  Decodable: array of Boolean;
  Index: LongInt;
  Track: TMediaTrack;
begin
  if (Engine = nil) or (Engine.Demuxer = nil) then
    Exit;
  Decodable := nil;
  SetLength(Decodable, Engine.Demuxer.TrackCount);
  for Index := 0 to Engine.Demuxer.TrackCount - 1 do
  begin
    Track := Engine.Demuxer.Tracks[Index];
    Decodable[Index] := ((Track.Kind = mkAudio) and (AudioDecoderClassOf(Track.Codec) <> nil)) or
      ((Track.Kind = mkVideo) and VideoDecoderRegistered(Track.Codec)) or (Track.Kind = mkSubtitle);
  end;
  Rows := DescribeMedia(Engine.Demuxer, Engine.Path, FileSizeOf(Engine.Path), Decodable);
  Dialog := TDialog.CreateDialog(ExtractFileName(Engine.Path) + ' Properties', DialogWidth, DialogHeight, Owner);
  try
    List := TListView.Create(Dialog.Root);
    List.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin,
      DialogHeight - 3 * DialogMargin - DialogButtonHeight);
    List.Anchors := [akLeft, akTop, akRight, akBottom];
    List.AddColumn('Property', 150);
    List.AddColumn('Value', 250);
    List.SpringColumn := 1;
    for Index := 0 to High(Rows) do
      List.AddRow([Rows[Index].Name, Rows[Index].Value]);
    Dialog.AddButton('Close', CloseResult, DialogWidth - DialogMargin - 80, DialogHeight - DialogMargin -
      DialogButtonHeight, 80, DialogButtonHeight, True, True);
    Say('properties ' + IntToStr(Length(Rows)) + ' rows, ' + IntToStr(Engine.Demuxer.TrackCount) + ' streams');
    Dialog.ShowModal;
  finally
    Dialog.Free;
  end;
end;

end.
