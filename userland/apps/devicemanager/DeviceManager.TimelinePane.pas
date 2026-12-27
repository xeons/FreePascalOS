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
  The timeline along the bottom of the Device Manager: the device
  manager's events, newest first (hot plug, bindings, waits, failures
  and each recovery step, the states of each device), for the device
  chosen and those below it, or every device when the machine or a
  group is chosen. It follows the event stream as the window does.

  Its bar filters by kind (Devices.Timeline's groups) and by severity
  (that and worse), and "Earlier boots" adds the boots the driver
  service kept (Devices.BootHistory), each under a line naming it.
}
unit DeviceManager.TimelinePane;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Panels,
  Controls.Labels,
  Controls.TextView,
  Controls.ComboBox,
  Controls.Toggles,
  Devices.Model,
  Devices.Timeline;

type
  TTimelinePane = class(TPanel)
  private
    FBar: TPanel;
    FHeading: TLabel;
    FKindBox: TComboBox;
    FSeverityBox: TComboBox;
    FEarlierBox: TCheckBox;
    FText: TTextView;
    FShown: Integer;
    FTree: TDeviceTree;
    FNode: TDeviceNode;
    FOnFilterChanged: TControlEvent;
    procedure FilterChanged(Sender: TControl);
  public
    constructor Create(AParent: TControl); override;
    { The events of Tree about Node (nil: every device). }
    procedure ShowEvents(Tree: TDeviceTree; Node: TDeviceNode);
    function Filter: TTimelineFilter;
    { Sets the filter (as --timeline-kind and the like do). }
    procedure SetFilter(Kind: Integer; Severity: TEventSeverity; Earlier: Boolean);
    { "kind failures severity warning boots earlier" }
    function FilterText: string;
    { How many entries it shows. }
    property Shown: Integer read FShown;
    property Text: TTextView read FText;
    property OnFilterChanged: TControlEvent read FOnFilterChanged write FOnFilterChanged;
  end;

implementation

uses
  Windowing.Fonts,
  Controls.LayoutRules;

const
  BarHeight = 26;

constructor TTimelinePane.Create(AParent: TControl);
var
  HeadingFont: TControlFont;
  Group: TEventKindGroup;
  Severity: TEventSeverity;
begin
  inherited Create(AParent);
  FBar := TPanel.Create(Self);
  FBar.SetBounds(0, 0, 0, BarHeight);
  FBar.Align := AlignTop;
  FHeading := TLabel.Create(FBar);
  FHeading.SetBounds(10, 4, 420, 20);
  HeadingFont := FHeading.OwnFont;
  HeadingFont.Bold := True;
  FHeading.OwnFont := HeadingFont;
  FHeading.Text := 'Timeline';
  FKindBox := TComboBox.Create(FBar);
  FKindBox.SetBounds(440, 2, 190, 22);
  FKindBox.Items.Add('Every kind');
  for Group := Low(TEventKindGroup) to High(TEventKindGroup) do
    FKindBox.Items.Add(EventKindGroupName(Group));
  FKindBox.ItemIndex := 0;
  FKindBox.Hint := 'Only the events of one kind';
  FKindBox.OnChange := @FilterChanged;
  FSeverityBox := TComboBox.Create(FBar);
  FSeverityBox.SetBounds(640, 2, 170, 22);
  for Severity := Low(TEventSeverity) to High(TEventSeverity) do
    if Severity = SeverityInformation then
      FSeverityBox.Items.Add('Every severity')
    else
      FSeverityBox.Items.Add(EventSeverityName(Severity) + ' and worse');
  FSeverityBox.ItemIndex := 0;
  FSeverityBox.Hint := 'Only the events this severe or worse';
  FSeverityBox.OnChange := @FilterChanged;
  FEarlierBox := TCheckBox.Create(FBar);
  FEarlierBox.Text := 'Earlier boots';
  FEarlierBox.SetBounds(820, 4, 130, 20);
  FEarlierBox.Hint := 'The boots the driver service kept too (the last 10), each under a line naming it';
  FEarlierBox.OnChange := @FilterChanged;
  FText := TTextView.Create(Self);
  FText.Align := AlignClient;
  FText.Margins := MakeSpacing(6, 2, 6, 4);
  FText.SetFont(FontFamilyFixed, 90, False);
  FText.Hint := 'The device manager''s events, newest first';
end;

function TTimelinePane.Filter: TTimelineFilter;
begin
  Result := DefaultTimelineFilter;
  if FKindBox.ItemIndex > 0 then
    Result.Kinds := [TEventKindGroup(FKindBox.ItemIndex - 1)];
  if FSeverityBox.ItemIndex > 0 then
    Result.MinimumSeverity := TEventSeverity(FSeverityBox.ItemIndex);
  Result.EarlierBoots := FEarlierBox.Checked;
end;

procedure TTimelinePane.SetFilter(Kind: Integer; Severity: TEventSeverity; Earlier: Boolean);
begin
  FKindBox.ItemIndex := Kind + 1;
  FSeverityBox.ItemIndex := Ord(Severity);
  FEarlierBox.Checked := Earlier;
end;

function TTimelinePane.FilterText: string;
begin
  if FKindBox.ItemIndex > 0 then
    Result := 'kind ' + EventKindGroupKey(TEventKindGroup(FKindBox.ItemIndex - 1))
  else
    Result := 'kind all';
  Result := Result + ' severity ' + EventSeverityKey(TEventSeverity(FSeverityBox.ItemIndex));
  if FEarlierBox.Checked then
    Result := Result + ' boots earlier'
  else
    Result := Result + ' boots this';
end;

procedure TTimelinePane.FilterChanged(Sender: TControl);
begin
  if FTree <> nil then
    ShowEvents(FTree, FNode);
  if Assigned(FOnFilterChanged) then
    FOnFilterChanged(Self);
end;

procedure TTimelinePane.ShowEvents(Tree: TDeviceTree; Node: TDeviceNode);
var
  Lines: TStringList;
  Wanted: TTimelineFilter;
  Scope: string;
begin
  FTree := Tree;
  FNode := Node;
  FShown := 0;
  if not Tree.HasDeviceManager then
  begin
    FHeading.Text := 'Timeline';
    FText.SetAllText('The kernel has no device manager (/dev/devices): no timeline.');
    Exit;
  end;
  Wanted := Filter;
  if (Node <> nil) and (Node <> Tree.Root) then
    Wanted.NodeId := Node.Id;
  Lines := TStringList.Create;
  try
    FShown := TimelineLines(Tree, Wanted, Lines);
    if (Wanted.NodeId = '') and (Tree.EventsLost > 0) then
      Lines.Add(Format('(%d older events of this boot are no longer kept)', [Tree.EventsLost]));
    if Lines.Count = 0 then
      Lines.Add('(no events)');
    if Wanted.NodeId = '' then
      Scope := 'every device'
    else
      Scope := Node.Name + ' and what is below it';
    if Wanted.EarlierBoots then
      FHeading.Text := Format('Timeline, %d boots: %d events, %s', [Length(Tree.EarlierBoots) + 1, FShown, Scope])
    else
      FHeading.Text := Format('Timeline of this boot: %d events, %s', [FShown, Scope]);
    FText.SetAllText(Lines.Text);
  finally
    Lines.Free;
  end;
end;

end.
