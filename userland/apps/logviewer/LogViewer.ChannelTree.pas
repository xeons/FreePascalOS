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
  The tree on the left of the Log Viewer:

    All Channels (12,345)
      System (8,120)
      Security (310)            "(own records)" for those who may read
      Application (3,900)        only their own; "(administrators)"
      Setup (15)                 where they may read nothing
      ...                        the channels sources registered
    Custom Views
      Failed log-ons             the user's saved filters

  Choosing a node is announced (OnChange); what it stands for is read
  with Choice.
}
unit LogViewer.ChannelTree;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.TreeView,
  Logging.Client,
  LogViewer.SavedViews;

type
  TTreeChoiceKind = (ChoiceAllChannels, ChoiceChannel, ChoiceViewsFolder, ChoiceView);

  TTreeChoice = record
    Kind: TTreeChoiceKind;
    { The channel's name, or the view's. }
    Name: string;
  end;

  TChannelTree = class
  private
    FTree: TTreeView;
    FChoices: array of TTreeChoice;
    FAllNode: TTreeNode;
    FViewsNode: TTreeNode;
    function AddChoice(Kind: TTreeChoiceKind; const Name: string): Pointer;
  public
    constructor Create(Parent: TControl);
    { Fills the tree, keeping the node chosen if it is still there. }
    procedure Fill(const Channels: TLogChannelInfos; const Views: TViewerFilters);
    { The records' counts again (the same channels). }
    procedure UpdateCounts(const Channels: TLogChannelInfos);
    function Choice: TTreeChoice;
    { Chooses the channel Name ('' all of them). }
    procedure ChooseChannel(const Name: string);
    procedure ChooseView(const Name: string);
    property Tree: TTreeView read FTree;
  end;

{ 12345 as "12,345". }
function GroupedNumber(Value: QWord): string;

implementation

uses
  Sys.LogProtocol,
  Controls.Icons;

function GroupedNumber(Value: QWord): string;
var
  Digits: string;
  Index: LongInt;
begin
  Digits := IntToStr(Value);
  Result := '';
  for Index := 1 to Length(Digits) do
  begin
    if (Index > 1) and ((Length(Digits) - Index + 1) mod 3 = 0) then
      Result := Result + ',';
    Result := Result + Digits[Index];
  end;
end;

constructor TChannelTree.Create(Parent: TControl);
begin
  inherited Create;
  FTree := TTreeView.Create(Parent);
  FTree.Hint := 'The channels of the log and the custom views';
end;

function TChannelTree.AddChoice(Kind: TTreeChoiceKind; const Name: string): Pointer;
begin
  SetLength(FChoices, Length(FChoices) + 1);
  FChoices[High(FChoices)].Kind := Kind;
  FChoices[High(FChoices)].Name := Name;
  Result := Pointer(PtrUInt(High(FChoices)));
end;

{ "System (8,120)"; "System (own records)", "Security (administrators)"
  where the caller may read its own records only, or none. }
function ChannelCaption(const Info: TLogChannelInfo): string;
begin
  if (Info.Flags and LogChannelFlagReadable) <> 0 then
    Result := Format('%s (%s)', [Info.Name, GroupedNumber(Info.RecordCount)])
  else if (Info.Flags and LogChannelFlagOwnRecords) <> 0 then
    Result := Info.Name + ' (own records)'
  else
    Result := Info.Name + ' (administrators)';
  if (Info.Flags and LogChannelFlagVolatile) <> 0 then
    Result := Result + ' - in memory';
end;

function AllCaption(const Channels: TLogChannelInfos): string;
var
  Index: LongInt;
  Total: QWord;
begin
  Total := 0;
  for Index := 0 to High(Channels) do
    if (Channels[Index].Flags and LogChannelFlagReadable) <> 0 then
      Inc(Total, Channels[Index].RecordCount);
  Result := Format('All Channels (%s)', [GroupedNumber(Total)]);
end;

procedure TChannelTree.UpdateCounts(const Channels: TLogChannelInfos);
var
  Index: LongInt;
begin
  if (FAllNode = nil) or (FAllNode.Count <> Length(Channels)) then
    Exit;
  FAllNode.Text := AllCaption(Channels);
  for Index := 0 to High(Channels) do
    if SameText(FChoices[PtrUInt(FAllNode[Index].Data)].Name, Channels[Index].Name) then
      FAllNode[Index].Text := ChannelCaption(Channels[Index]);
end;

procedure TChannelTree.Fill(const Channels: TLogChannelInfos; const Views: TViewerFilters);
var
  Previous: TTreeChoice;
  Index: LongInt;
  Node: TTreeNode;
begin
  Previous := Choice;
  FTree.Clear;
  FChoices := nil;
  FAllNode := FTree.AddRoot(AllCaption(Channels));
  FAllNode.Data := AddChoice(ChoiceAllChannels, '');
  FAllNode.SetIcon(StockIconComputer);
  for Index := 0 to High(Channels) do
  begin
    Node := FAllNode.Add(ChannelCaption(Channels[Index]));
    Node.Data := AddChoice(ChoiceChannel, Channels[Index].Name);
    Node.SetIcon(StockIconDocument);
  end;
  FAllNode.Expanded := True;
  FViewsNode := FTree.AddRoot('Custom Views');
  FViewsNode.Data := AddChoice(ChoiceViewsFolder, '');
  FViewsNode.SetIcon(StockIconFolder);
  for Index := 0 to High(Views) do
  begin
    Node := FViewsNode.Add(Views[Index].Name);
    Node.Data := AddChoice(ChoiceView, Views[Index].Name);
    Node.SetIcon(StockIconFavourites);
  end;
  FViewsNode.Expanded := True;
  case Previous.Kind of
    ChoiceChannel: ChooseChannel(Previous.Name);
    ChoiceView: ChooseView(Previous.Name);
    ChoiceViewsFolder: FTree.Selected := FViewsNode;
  else
    FTree.Selected := FAllNode;
  end;
end;

function TChannelTree.Choice: TTreeChoice;
var
  Index: PtrUInt;
begin
  Result.Kind := ChoiceAllChannels;
  Result.Name := '';
  if FTree.Selected = nil then
    Exit;
  Index := PtrUInt(FTree.Selected.Data);
  if Index < PtrUInt(Length(FChoices)) then
    Result := FChoices[Index];
end;

procedure TChannelTree.ChooseChannel(const Name: string);
var
  Index: LongInt;
begin
  if (Name = '') or (FAllNode = nil) then
  begin
    FTree.Selected := FAllNode;
    Exit;
  end;
  for Index := 0 to FAllNode.Count - 1 do
    if SameText(FChoices[PtrUInt(FAllNode[Index].Data)].Name, Name) then
    begin
      FTree.Selected := FAllNode[Index];
      Exit;
    end;
  FTree.Selected := FAllNode;
end;

procedure TChannelTree.ChooseView(const Name: string);
var
  Index: LongInt;
begin
  if FViewsNode = nil then
    Exit;
  for Index := 0 to FViewsNode.Count - 1 do
    if SameText(FViewsNode[Index].Text, Name) then
    begin
      FTree.Selected := FViewsNode[Index];
      Exit;
    end;
  FTree.Selected := FAllNode;
end;

end.
