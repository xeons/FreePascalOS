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
  The device chosen, on the right: a band with its name, its status
  with the reason and the status code, and a Copy button, then its pages (Overview, Identifiers, Resources,
  Driver, Log, Details: DeviceManager.DevicePages) as tabs, each text
  that can be selected. Copy puts the page shown on the clipboard.
}
unit DeviceManager.DetailPane;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Panels,
  Controls.Labels,
  Controls.Buttons,
  Controls.TabControl,
  Controls.TextView,
  Devices.Model,
  Devices.Views,
  DeviceManager.DevicePages;

type
  TDetailPane = class(TPanel)
  private
    FBand: TPanel;
    FTitle: TLabel;
    FStatus: TLabel;
    FCopyButton: TButton;
    FTabs: TTabControl;
    FTexts: array[TDevicePage] of TTextView;
    FNode: TDeviceNode;
    FItem: TDeviceViewItem;
    procedure CopyClicked(Sender: TControl);
    procedure TabsChanged(Sender: TControl);
    function GetPage: TDevicePage;
    procedure SetPage(Value: TDevicePage);
  public
    OnPageChange: TControlEvent;
    constructor Create(AParent: TControl); override;
    { Shows Item's device (or the resource or group it is). }
    procedure ShowItem(Item: TDeviceViewItem; Tree: TDeviceTree; LogLines, Rates: TStrings);
    procedure ShowNothing(const Why: string);
    procedure CopyToClipboard;
    property Page: TDevicePage read GetPage write SetPage;
    property Tabs: TTabControl read FTabs;
    property CopyButton: TButton read FCopyButton;
    property Node: TDeviceNode read FNode;
  end;

implementation

uses
  Windowing.Fonts,
  Controls.Clipboard,
  Controls.LayoutRules;

const
  BandHeight = 48;

constructor TDetailPane.Create(AParent: TControl);
var
  Each: TDevicePage;
  Holder: TControl;
  TitleFont: TControlFont;
begin
  inherited Create(AParent);
  FBand := TPanel.Create(Self);
  FBand.SetBounds(0, 0, 0, BandHeight);
  FBand.Align := AlignTop;
  FCopyButton := TButton.Create(FBand);
  FCopyButton.Text := '&Copy';
  FCopyButton.Hint := 'Copy the page shown';
  FCopyButton.SetBounds(0, 0, 80, 24);
  FCopyButton.Align := AlignRight;
  FCopyButton.Margins := MakeSpacing(4, 12, 8, 12);
  FCopyButton.OnClick := @CopyClicked;
  FTitle := TLabel.Create(FBand);
  FTitle.SetBounds(0, 0, 0, 22);
  FTitle.Align := AlignTop;
  FTitle.Margins := MakeSpacing(10, 6, 4, 0);
  TitleFont := FTitle.OwnFont;
  TitleFont.Bold := True;
  FTitle.OwnFont := TitleFont;
  FStatus := TLabel.Create(FBand);
  FStatus.Align := AlignClient;
  FStatus.Margins := MakeSpacing(10, 2, 4, 4);
  FTabs := TTabControl.Create(Self);
  FTabs.Align := AlignClient;
  FTabs.Margins := MakeSpacing(6, 2, 6, 6);
  for Each := Low(TDevicePage) to High(TDevicePage) do
  begin
    Holder := FTabs.AddPage(DevicePageCaptions[Each]);
    FTexts[Each] := TTextView.Create(Holder);
    FTexts[Each].Align := AlignClient;
    FTexts[Each].WordWrap := Each in [PageOverview, PageDriver];
    FTexts[Each].SetFont(FontFamilyFixed, 90, False);
  end;
  FTabs.OnChange := @TabsChanged;
  ShowNothing('Choose a device on the left.');
end;

function TDetailPane.GetPage: TDevicePage;
begin
  if (FTabs.PageIndex >= Ord(Low(TDevicePage))) and (FTabs.PageIndex <= Ord(High(TDevicePage))) then
    Result := TDevicePage(FTabs.PageIndex)
  else
    Result := PageOverview;
end;

procedure TDetailPane.SetPage(Value: TDevicePage);
begin
  FTabs.PageIndex := Ord(Value);
end;

procedure TDetailPane.TabsChanged(Sender: TControl);
begin
  if Assigned(OnPageChange) then
    OnPageChange(Self);
end;

function ResourceItemText(Item: TDeviceViewItem): string;
var
  Index: Integer;
begin
  Result := Item.Text + LineEnding + LineEnding;
  if Item.Interrupt <> nil then
  begin
    Result := Result + Format('Vector %.2xh, %s, processor %d, %s%s', [Item.Interrupt.Vector, Item.Interrupt.KindText,
      Item.Interrupt.TargetProcessor, BoolToStr(Item.Interrupt.LevelTriggered, 'level triggered', 'edge triggered'),
      BoolToStr(Item.Interrupt.ActiveLow, ', active low', '')]) + LineEnding;
    Result := Result + Format('%d interrupts since the start', [Item.Interrupt.Count]) + LineEnding + LineEnding;
    Result := Result + 'Handlers:' + LineEnding;
    for Index := 0 to High(Item.Interrupt.Owners) do
      if Item.Interrupt.Owners[Index].Node <> nil then
        Result := Result + '  ' + Item.Interrupt.Owners[Index].Node.Name + '  [' +
          Item.Interrupt.Owners[Index].Node.Id + ']' + LineEnding
      else
        Result := Result + '  ' + Item.Interrupt.Owners[Index].Text + LineEnding;
  end
  else if Item.Node <> nil then
    Result := Result + 'Used by ' + Item.Node.Name + '  [' + Item.Node.Id + ']' + LineEnding;
end;

procedure TDetailPane.ShowItem(Item: TDeviceViewItem; Tree: TDeviceTree; LogLines, Rates: TStrings);
var
  Each: TDevicePage;
begin
  FItem := Item;
  if Item = nil then
  begin
    ShowNothing('Choose a device on the left.');
    Exit;
  end;
  FNode := Item.Node;
  if (Item.Resource <> nil) or (Item.Interrupt <> nil) then
  begin
    FTitle.Text := Item.Text;
    FStatus.Text := Item.Detail;
    FTexts[PageOverview].SetAllText(ResourceItemText(Item));
    for Each := Succ(PageOverview) to High(TDevicePage) do
      if FNode <> nil then
        FTexts[Each].SetAllText(DevicePageText(FNode, Each, Tree, LogLines, Rates))
      else
        FTexts[Each].SetAllText('');
    FCopyButton.Enabled := True;
    Exit;
  end;
  if FNode = nil then
  begin
    FTitle.Text := Item.Text;
    FStatus.Text := Format('%s devices', [Item.Detail]);
    for Each := Low(TDevicePage) to High(TDevicePage) do
      FTexts[Each].SetAllText('');
    FTexts[PageOverview].SetAllText(Format('%s: %s devices. Choose one to see it here.', [Item.Text, Item.Detail]));
    FCopyButton.Enabled := False;
    Exit;
  end;
  FTitle.Text := FNode.Name;
  FStatus.Text := Format('%s %s - %s', [StatusMark(FNode.Status), StatusName(FNode.Status), FNode.StatusText]);
  if FNode.StatusCode <> '' then
    FStatus.Text := FStatus.Text + '   ' + FNode.StatusCode;
  for Each := Low(TDevicePage) to High(TDevicePage) do
    FTexts[Each].SetAllText(DevicePageText(FNode, Each, Tree, LogLines, Rates));
  FCopyButton.Enabled := True;
end;

procedure TDetailPane.ShowNothing(const Why: string);
var
  Each: TDevicePage;
begin
  FNode := nil;
  FItem := nil;
  FTitle.Text := 'No device chosen';
  FStatus.Text := Why;
  for Each := Low(TDevicePage) to High(TDevicePage) do
    FTexts[Each].SetAllText('');
  FCopyButton.Enabled := False;
end;

procedure TDetailPane.CopyToClipboard;
begin
  if FCopyButton.Enabled then
    SetClipboardText(FTitle.Text + LineEnding + FTexts[Page].AllText);
end;

procedure TDetailPane.CopyClicked(Sender: TControl);
begin
  CopyToClipboard;
end;

end.
