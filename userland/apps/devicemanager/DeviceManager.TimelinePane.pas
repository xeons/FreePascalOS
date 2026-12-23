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
  manager's events of this boot, newest first (hot plug, bindings,
  waits, failures, the states of each device), for the device chosen
  and those below it, or every device when the machine or a group is
  chosen. It follows the event stream as the window does.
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
  Devices.Model;

type
  TTimelinePane = class(TPanel)
  private
    FHeading: TLabel;
    FText: TTextView;
    FShown: Integer;
  public
    constructor Create(AParent: TControl); override;
    { The events of Tree about Node (nil: every device). }
    procedure ShowEvents(Tree: TDeviceTree; Node: TDeviceNode);
    { How many entries it shows. }
    property Shown: Integer read FShown;
    property Text: TTextView read FText;
  end;

implementation

uses
  Windowing.Fonts,
  Controls.LayoutRules,
  Devices.ManagerOutput;

const
  HeadingHeight = 20;

constructor TTimelinePane.Create(AParent: TControl);
var
  HeadingFont: TControlFont;
begin
  inherited Create(AParent);
  FHeading := TLabel.Create(Self);
  FHeading.SetBounds(0, 0, 0, HeadingHeight);
  FHeading.Align := AlignTop;
  FHeading.Margins := MakeSpacing(10, 3, 10, 0);
  HeadingFont := FHeading.OwnFont;
  HeadingFont.Bold := True;
  FHeading.OwnFont := HeadingFont;
  FHeading.Text := 'Timeline';
  FText := TTextView.Create(Self);
  FText.Align := AlignClient;
  FText.Margins := MakeSpacing(6, 2, 6, 4);
  FText.SetFont(FontFamilyFixed, 90, False);
  FText.Hint := 'The device manager''s events of this boot, newest first';
end;

procedure TTimelinePane.ShowEvents(Tree: TDeviceTree; Node: TDeviceNode);
var
  Index: Integer;
  NodeId: string;
  Newest: TStringList;
begin
  FShown := 0;
  if not Tree.HasDeviceManager then
  begin
    FHeading.Text := 'Timeline';
    FText.SetAllText('The kernel has no device manager (/dev/devices): no timeline.');
    Exit;
  end;
  NodeId := '';
  if (Node <> nil) and (Node <> Tree.Root) then
    NodeId := Node.Id;
  Newest := TStringList.Create;
  try
    for Index := Tree.EventCount - 1 downto 0 do
      if EventConcerns(Tree, Tree.Event(Index), NodeId) then
        Newest.Add(EventLine(Tree.Event(Index)));
    FShown := Newest.Count;
    if (NodeId = '') and (Tree.EventsLost > 0) then
      Newest.Add(Format('(%d older events of this boot are no longer kept)', [Tree.EventsLost]));
    if Newest.Count = 0 then
      Newest.Add('(no events)');
    if NodeId = '' then
      FHeading.Text := Format('Timeline of this boot: %d events, every device', [FShown])
    else
      FHeading.Text := Format('Timeline of this boot: %d events of %s and what is below it', [FShown, Node.Name]);
    FText.SetAllText(Newest.Text);
  finally
    Newest.Free;
  end;
end;

end.
