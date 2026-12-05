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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Which processors a process may run on: the processors drawn as they
  sit (SystemPanels.ProcessorDiagram: packages, cores, the kind of each
  core) with a check box on each, the ones it may use now checked, and
  quick choices - every processor, the performance cores only, the
  efficient cores only (on hybrid processors). OK sets the affinity
  (CallSetAffinitySet); the processes it starts afterwards inherit it.
  The kernel decides who may: root any process, others their own.
}
unit SystemPanels.AffinityDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows;

{ True if the affinity was changed. }
function SetAffinityWithDialog(Owner: TWindow; ProcessId: QWord; const Name: string): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Sys.Processors,
  Controls.Base,
  Controls.Labels,
  Controls.Buttons,
  Controls.CommonDialogs,
  Controls.MessageBoxes,
  SystemPanels.ProcessorLayout,
  SystemPanels.ProcessorDiagram,
  SystemPanels.SchedulingText,
  SystemPanels.Report;

const
  { Logical units. }
  DialogWidth = 520;
  QuickButtonWidth = 150;
  QuickButtonHeight = 24;
  ProgramName = 'Processor Affinity';

type
  TAffinityDialog = class(TCommonDialog)
  private
    FProcessId: QWord;
    FName: string;
    FDiagram: TProcessorDiagram;
    FSummary: TLabel;
    FAllButton: TButton;
    FPerformanceButton: TButton;
    FEfficientButton: TButton;
    procedure ShowSummary;
    procedure DiagramToggled(Sender: TControl);
    procedure AllClicked(Sender: TControl);
    procedure PerformanceClicked(Sender: TControl);
    procedure EfficientClicked(Sender: TControl);
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
  public
    constructor CreateFor(AOwner: TWindow; ProcessId: QWord; const Name: string);
  end;

constructor TAffinityDialog.CreateFor(AOwner: TWindow; ProcessId: QWord; const Name: string);
var
  Topology: TProcessorTopologyArray;
  Current: TProcessorMask;
  Explanation: TLabel;
  Top, DiagramHeight, Height, Index: LongInt;
  Hybrid: Boolean;
begin
  Topology := GetProcessorTopology;
  { The diagram's height follows the layout; the dialog fits it. }
  DiagramHeight := ProcessorDiagramHeight(Topology, DialogWidth - 2 * DialogMargin);
  if DiagramHeight > 420 then
    DiagramHeight := 420;
  Height := DialogMargin + 26 + DiagramHeight + 8 + QuickButtonHeight + 8 + 22 + DialogButtonHeight + DialogMargin;
  inherited CreateDialog('Processor Affinity - ' + Name, DialogWidth, Height, AOwner);
  FProcessId := ProcessId;
  FName := Name;
  Explanation := TLabel.Create(Root);
  Explanation.ShowsMnemonic := False;
  Explanation.Text := 'Which processors may ' + Name + ' (' + IntToStr(ProcessId) + ') run on?';
  Explanation.SetBounds(DialogMargin + 4, DialogMargin + 2, DialogWidth - 2 * DialogMargin - 8, 18);
  Top := DialogMargin + 26;
  FDiagram := TProcessorDiagram.Create(Root);
  FDiagram.SetTopology(Topology);
  FDiagram.Checkable := True;
  FDiagram.OnToggled := @DiagramToggled;
  FDiagram.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, DiagramHeight);
  if GetProcessAffinity(ProcessId, Current) = 0 then
    for Index := 0 to High(Topology) do
      FDiagram.Checked[Topology[Index].ProcessorIndex] := MaskHas(Current, Topology[Index].ProcessorIndex);
  Top := Top + DiagramHeight + 8;
  Hybrid := LayoutIsHybrid(FDiagram.ProcessorLayout);
  FAllButton := TButton.Create(Root);
  FAllButton.Text := '&All processors';
  FAllButton.SetBounds(DialogMargin, Top, QuickButtonWidth - 20, QuickButtonHeight);
  FAllButton.OnClick := @AllClicked;
  FPerformanceButton := TButton.Create(Root);
  FPerformanceButton.Text := '&Performance cores only';
  FPerformanceButton.SetBounds(DialogMargin + QuickButtonWidth - 14, Top, QuickButtonWidth + 10, QuickButtonHeight);
  FPerformanceButton.OnClick := @PerformanceClicked;
  FPerformanceButton.Enabled := Hybrid;
  FEfficientButton := TButton.Create(Root);
  FEfficientButton.Text := '&Efficient cores only';
  FEfficientButton.SetBounds(DialogMargin + 2 * QuickButtonWidth + 2, Top, QuickButtonWidth, QuickButtonHeight);
  FEfficientButton.OnClick := @EfficientClicked;
  FEfficientButton.Enabled := Hybrid;
  Top := Top + QuickButtonHeight + 8;
  FSummary := TLabel.Create(Root);
  FSummary.ShowsMnemonic := False;
  FSummary.SetBounds(DialogMargin + 4, Top, DialogWidth - 2 * DialogMargin - 8, 18);
  AddOkAndCancel(DialogWidth, Height);
  ShowSummary;
end;

function CheckedMask(Diagram: TProcessorDiagram): TProcessorMask;
var
  Processor: LongWord;
begin
  ClearProcessorMask(Result);
  for Processor := 0 to AbiMaximumProcessors - 1 do
    if Diagram.Checked[Processor] then
      IncludeInMask(Result, Processor);
end;

procedure TAffinityDialog.ShowSummary;
var
  Mask: TProcessorMask;
begin
  Mask := CheckedMask(FDiagram);
  if MaskIsEmpty(Mask) then
    FSummary.Text := 'No processor chosen.'
  else
    FSummary.Text := IntToStr(MaskCount(Mask)) + ' of ' + IntToStr(FDiagram.ProcessorLayout.ProcessorCount) +
      ' processors: ' + ProcessorListText(Mask);
  OkButton.Enabled := not MaskIsEmpty(Mask);
end;

procedure TAffinityDialog.DiagramToggled(Sender: TControl);
begin
  ShowSummary;
end;

procedure TAffinityDialog.AllClicked(Sender: TControl);
begin
  FDiagram.CheckAll(True);
  ShowSummary;
end;

procedure TAffinityDialog.PerformanceClicked(Sender: TControl);
begin
  FDiagram.CheckOnly(ProcessorsOfCoreType(FDiagram.ProcessorLayout, ProcessorCoreTypePerformance));
  ShowSummary;
end;

procedure TAffinityDialog.EfficientClicked(Sender: TControl);
begin
  FDiagram.CheckOnly(ProcessorsOfCoreType(FDiagram.ProcessorLayout, ProcessorCoreTypeEfficient));
  ShowSummary;
end;

procedure TAffinityDialog.Showing;
var
  Processor: LongWord;
  Cell: TRectangle;
begin
  FocusControl(FDiagram);
  inherited Showing;
  Say('dialog ' + Title);
  for Processor := 0 to FDiagram.ProcessorLayout.ProcessorCount - 1 do
  begin
    Cell := FDiagram.CellBounds(Processor);
    SayPlace('affinity-cpu-' + IntToStr(Processor), Self, FDiagram, (Cell.Left + Cell.Right) div 2,
      (Cell.Top + Cell.Bottom) div 2);
  end;
  SayControlPlace('affinity-all', Self, FAllButton);
  SayControlPlace('affinity-performance', Self, FPerformanceButton);
  SayControlPlace('affinity-efficient', Self, FEfficientButton);
  SayControlPlace('affinity-ok', Self, OkButton);
end;

function TAffinityDialog.Accept: Boolean;
var
  Mask: TProcessorMask;
  Status: Int64;
begin
  Mask := CheckedMask(FDiagram);
  if MaskIsEmpty(Mask) then
    Exit(False);
  Status := SetProcessAffinity(FProcessId, Mask);
  Result := Status = 0;
  if Result then
    Say('affinity ' + IntToStr(FProcessId) + ' ' + ProcessorListText(Mask))
  else
    ShowMessageBox(ProgramName, 'The affinity of ' + FName + ' could not be set:'#10 +
      SchedulingErrorText(LongInt(-Status)) + '.', MessageOk, SignError, Self);
end;

function SetAffinityWithDialog(Owner: TWindow; ProcessId: QWord; const Name: string): Boolean;
var
  Dialog: TAffinityDialog;
begin
  Dialog := TAffinityDialog.CreateFor(Owner, ProcessId, Name);
  try
    Result := Dialog.Execute;
  finally
    Dialog.Free;
  end;
end;

end.
