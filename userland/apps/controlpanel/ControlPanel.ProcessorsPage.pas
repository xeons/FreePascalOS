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
  The Processors page, for those who want to see and arrange how the
  processors are used. Four tabs:

    Layout   the packages, cores and hardware threads drawn as they sit
             (SystemPanels.ProcessorDiagram), coloured by the kind of
             core, with how busy each is; a processor chosen there can
             be taken offline or brought back (an administrator's, never
             the boot processor or the last one running, after asking)
    Details  a line per processor and the memory nodes
             (ControlPanel.ProcessorDetailsTab)
    Groups   the named scheduling groups, made and changed at once
             (ControlPanel.GroupsTab)
    Startup  isolated processors and the real-time limit, kernel options
             of the next boots (ControlPanel.BootOptionsTab): the only
             part Apply makes

  The layout, the use and the groups move on every second.
}
unit ControlPanel.ProcessorsPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Processors,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.TabControl,
  SystemPanels.ProcessorDiagram,
  ControlPanel.Pages,
  ControlPanel.ProcessorDetailsTab,
  ControlPanel.GroupsTab,
  ControlPanel.BootOptionsTab;

type
  TProcessorsPage = class(TSettingsPage)
  private
    FTabs: TTabControl;
    FSummary: TLabel;
    FDiagram: TProcessorDiagram;
    FChosen: TLabel;
    FOnlineButton: TButton;
    FDetails: TProcessorDetailsTab;
    FGroups: TGroupsTab;
    FStartup: TBootOptionsTab;
    FTopology: TProcessorTopologyArray;
    FLastUsages: TProcessorUsageArray;
    procedure ReadTopology;
    procedure ShowUsage;
    procedure DiagramSelected(Sender: TControl);
    procedure UpdateOnlineButton;
    procedure OnlineClicked(Sender: TControl);
    procedure StartupEdited(Sender: TControl);
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
    procedure Tick; override;
  end;

implementation

uses
  Drawing.Rectangles,
  Sys.SystemSettings,
  Windowing.Connection,
  Controls.Dialogs,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  SystemPanels.ProcessorLayout,
  ControlPanel.Report;

const
  TabsTop = 22;
  TabsHeight = PageHeight - TabsTop - PageMargin + 4;
  { Inside the Layout tab (logical units). }
  TabInset = 4;
  DiagramTop = 22;
  ActionHeight = 24;

constructor TProcessorsPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Tab: TControl;
  InnerWidth: LongInt;
  InnerHeight: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  FTabs := TTabControl.Create(Self);
  FTabs.SetBounds(PageMargin - 4, TabsTop, PageWidth - 2 * PageMargin + 8, TabsHeight);
  FTabs.Anchors := StretchBoth;
  Tab := FTabs.AddPage('&Layout');
  FDetails := TProcessorDetailsTab.Create(FTabs.AddPage('&Details'));
  FDetails.Align := AlignClient;
  FGroups := TGroupsTab.CreateTab(FTabs.AddPage('&Groups'), AWindow);
  FGroups.Align := AlignClient;
  FStartup := TBootOptionsTab.CreateTab(FTabs.AddPage('&Startup'), AWindow);
  FStartup.Align := AlignClient;
  FStartup.OnEdited := @StartupEdited;
  { The Layout tab's controls are placed for its size in the page as
    made, and anchored in it. }
  FTabs.DesignPagesForBounds;
  { The Startup tab fills its page: placed for the page's size as made. }
  FStartup.SetDesignSize(FStartup.Parent.DesignWidth, FStartup.Parent.DesignHeight);
  Tab.ReflowsWrappedChildren := True;
  InnerWidth := Tab.DesignWidth - 2 * TabInset;
  InnerHeight := Tab.DesignHeight - TabInset;
  FSummary := TLabel.Create(Tab);
  FSummary.ShowsMnemonic := False;
  FSummary.SetBounds(TabInset, 2, InnerWidth, 18);
  FSummary.Anchors := StretchAcross;
  FSummary.WordWrap := True;
  FDiagram := TProcessorDiagram.Create(Tab);
  FDiagram.CompactWhenCramped := True;
  FDiagram.GrowToFit := True;
  FDiagram.Selectable := True;
  FDiagram.OnSelected := @DiagramSelected;
  FDiagram.SetBounds(TabInset, DiagramTop, InnerWidth, InnerHeight - DiagramTop - ActionHeight - 6);
  FDiagram.Anchors := StretchBoth;
  FChosen := TLabel.Create(Tab);
  FChosen.ShowsMnemonic := False;
  FChosen.SetBounds(TabInset, InnerHeight - ActionHeight + 3, InnerWidth - 130, 18);
  FChosen.Anchors := StretchAcrossBottom;
  FChosen.Text := 'Choose a processor to take it offline or back.';
  FOnlineButton := TButton.Create(Tab);
  FOnlineButton.Text := 'Take &offline...';
  FOnlineButton.SetBounds(TabInset + InnerWidth - 120, InnerHeight - ActionHeight, 120, ActionHeight);
  FOnlineButton.Anchors := KeepBottomRight;
  FOnlineButton.OnClick := @OnlineClicked;
  FOnlineButton.Enabled := False;
end;

function TProcessorsPage.PageName: string;
begin
  Result := 'processors';
end;

procedure TProcessorsPage.ReadTopology;
var
  Shape: TProcessorLayout;
  Hybrid: string;
begin
  FTopology := GetProcessorTopology;
  FDiagram.SetTopology(FTopology);
  FDetails.ShowTopology(FTopology);
  Shape := FDiagram.ProcessorLayout;
  FSummary.Text := LayoutSummaryText(Shape);
  Hybrid := HybridSummaryText(Shape);
  if Hybrid <> '' then
    FSummary.Text := FSummary.Text + ': ' + Hybrid;
  Say(Format('processors %d packages %d cores %d online %d isolated %d', [Shape.ProcessorCount,
    Length(Shape.Packages), Shape.CoreCount, Shape.OnlineCount, Shape.IsolatedCount]));
end;

{ Each processor's share of the time since the last look. }
procedure TProcessorsPage.ShowUsage;
var
  Usages: TProcessorUsageArray;
  Index: Integer;
  Busy, All: QWord;
  Tenths: LongInt;
begin
  Usages := GetProcessorUsages;
  for Index := 0 to High(Usages) do
  begin
    if Index > High(FLastUsages) then
      Continue;
    Busy := Usages[Index].BusyNanoseconds - FLastUsages[Index].BusyNanoseconds;
    All := Busy + (Usages[Index].IdleNanoseconds - FLastUsages[Index].IdleNanoseconds);
    Tenths := 0;
    if All > 0 then
      Tenths := LongInt(Busy * 1000 div All);
    FDiagram.SetShare(Index, Tenths);
    FDiagram.SetNote(Index, IntToStr((Tenths + 5) div 10) + '%');
  end;
  FLastUsages := Usages;
end;

procedure TProcessorsPage.LoadSettings;
begin
  ReadTopology;
  FLastUsages := GetProcessorUsages;
  FGroups.Refresh;
  FStartup.Load;
  UpdateOnlineButton;
end;

procedure TProcessorsPage.UpdateOnlineButton;
var
  Index: Integer;
  Chosen: LongInt;
  Online: Boolean;
begin
  Chosen := FDiagram.SelectedProcessor;
  FOnlineButton.Enabled := False;
  if Chosen < 0 then
    Exit;
  Online := True;
  for Index := 0 to High(FTopology) do
    if FTopology[Index].ProcessorIndex = LongWord(Chosen) then
      Online := FTopology[Index].Online <> 0;
  if Online then
    FOnlineButton.Text := 'Take &offline...'
  else
    FOnlineButton.Text := 'Bring &online';
  { Never the boot processor, nor the last one running. }
  FOnlineButton.Enabled := (Chosen <> 0) and (not Online or (FDiagram.ProcessorLayout.OnlineCount > 1));
  if Chosen = 0 then
    FChosen.Text := 'CPU 0 keeps time and always runs.'
  else
    FChosen.Text := 'CPU ' + IntToStr(Chosen) + ' is ' + BoolToStr(Online, 'running.', 'offline.');
end;

procedure TProcessorsPage.DiagramSelected(Sender: TControl);
begin
  Say('processor-chosen ' + IntToStr(FDiagram.SelectedProcessor));
  UpdateOnlineButton;
end;

procedure TProcessorsPage.OnlineClicked(Sender: TControl);
var
  Chosen: LongInt;
  TakeOffline: Boolean;
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Chosen := FDiagram.SelectedProcessor;
  if Chosen <= 0 then
    Exit;
  TakeOffline := FOnlineButton.Text <> 'Bring &online';
  if TakeOffline and (ShowMessageBox('Processors', 'Take CPU ' + IntToStr(Chosen) + ' offline?'#10#10 +
     'Its threads move to the other processors, and it idles'#10'until it is brought back or the computer restarts.',
     MessageYesNo, SignQuestion, Window) <> ResultYes) then
    Exit;
  Request := NewSystemSettingsRequest(SystemRequestSetProcessorOnline);
  Request.ProcessorIndex := LongWord(Chosen);
  if not TakeOffline then
    Request.Flags := SystemFlagOnline;
  Error := SendAsAdministrator(Window, Request);
  if Error = ErrorNone then
    Say(Format('applied processor %d %s', [Chosen, BoolToStr(TakeOffline, 'offline', 'online')]))
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Processors', 'CPU ' + IntToStr(Chosen) + ' could not be changed.'#10 + RefusalText(Error),
      MessageOk, SignError, Window);
  ReadTopology;
  UpdateOnlineButton;
end;

procedure TProcessorsPage.StartupEdited(Sender: TControl);
begin
  if FStartup.Modified then
    MarkModified;
end;

function TProcessorsPage.Apply: Boolean;
begin
  Result := FStartup.Apply;
  if Result then
    inherited Apply;
end;

procedure TProcessorsPage.Tick;
begin
  ShowUsage;
  FGroups.Refresh;
end;

procedure TProcessorsPage.TellPlaces;
const
  Names: array[0..3] of string = ('layout', 'details', 'groups', 'startup');
var
  Index: LongInt;
  Tab: TRectangle;
  Cell: TRectangle;
begin
  for Index := 0 to FTabs.PageCount - 1 do
  begin
    Tab := FTabs.TabBounds(Index);
    SayPlace('processors-tab-' + Names[Index], Window, FTabs, (Tab.Left + Tab.Right) div 2,
      (Tab.Top + Tab.Bottom) div 2);
  end;
  for Index := 0 to High(FTopology) do
  begin
    Cell := FDiagram.CellBounds(FTopology[Index].ProcessorIndex);
    if RectangleWidth(Cell) > 0 then
      SayPlace('processor-' + IntToStr(FTopology[Index].ProcessorIndex), Window, FDiagram,
        (Cell.Left + Cell.Right) div 2, (Cell.Top + Cell.Bottom) div 2);
  end;
  SayControlPlace('processor-online', Window, FOnlineButton);
  FGroups.TellPlaces;
  FStartup.TellPlaces;
end;

end.
