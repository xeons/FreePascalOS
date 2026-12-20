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
  The Thunderbolt and USB4 page: the devices connected (Sys.Usb4) and
  when their tunnels are set up.

    Connected devices    every dock, display or drive on a USB4 or
                         Thunderbolt port: its name (from the device's
                         own ROM), how it is connected (link generation
                         and lanes) and whether its PCIe tunnel is up,
                         waits for approval or is not allowed
    Allow PCIe           approves the chosen device's PCIe tunnel until
                         it is unplugged (an administrator's): a PCIe
                         device can read and write the computer's memory
    When a device is plugged in   never tunnel; ask (USB and displays at
                         once, PCIe after approval; the default); always
                         (an administrator's, kept: Devices/Usb4Tunnels)
    The host interfaces: their state and what the firmware handed over.
}
unit ControlPanel.Usb4Page;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.ListView,
  Sys.Usb4,
  ControlPanel.Pages;

type
  TUsb4Page = class(TSettingsPage)
  private
    FList: TListView;
    FApproveButton: TButton;
    FPolicy: TComboBox;
    FMeaning: TLabel;
    FStatus: TLabel;
    FLoadedPolicy: LongInt;
    FUids: array of QWord;
    FPending: array of Boolean;
    FNames: array of string;
    FSignature: string;
    function AddLabel(ATop, ALeft, AWidth: LongInt; const ACaption: string; Bold: Boolean = False): TLabel;
    procedure ShowDevices(constref Snapshot: TUsb4Snapshot);
    procedure ShowStatus(constref Snapshot: TUsb4Snapshot);
    procedure Refresh(Force: Boolean);
    procedure ListChanged(Sender: TControl);
    procedure PolicyChanged(Sender: TControl);
    procedure ApproveClicked(Sender: TControl);
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function SettingsGroups: TStringArray; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
    procedure Tick; override;
  end;

implementation

uses
  Sys.SystemSettings,
  Controls.Dialogs,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  ControlPanel.Report;

const
  ListTop = 26;
  ListHeight = 150;
  ButtonTop = ListTop + ListHeight + 6;
  ButtonWidth = 110;
  ButtonHeight = 23;
  PolicyTop = ButtonTop + ButtonHeight + 18;
  MeaningTop = PolicyTop + 26;
  StatusTop = MeaningTop + 40;
  StatusLines = 5;
  PolicyLeft = PageMargin + 170;
  { The choices in the list's order. }
  PolicyChoices: array[0..2] of LongWord = (Usb4TunnelPolicyAsk, Usb4TunnelPolicyAlways, Usb4TunnelPolicyNever);
  PolicyCaptions: array[0..2] of string = ('Ask before PCIe devices', 'Always connect everything',
    'Never connect (list only)');

function TUsb4Page.AddLabel(ATop, ALeft, AWidth: LongInt; const ACaption: string; Bold: Boolean): TLabel;
var
  Font: TControlFont;
begin
  Result := TLabel.Create(Self);
  Result.ShowsMnemonic := False;
  Result.Text := ACaption;
  Result.SetBounds(ALeft, ATop, AWidth, 17);
  if ALeft + AWidth = PageWidth - PageMargin then
  begin
    Result.Anchors := StretchAcross;
    Result.WordWrap := True;
  end;
  if Bold then
  begin
    Font := Result.OwnFont;
    Font.Bold := True;
    Result.OwnFont := Font;
  end;
end;

constructor TUsb4Page.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Caption: TLabel;
  Index: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  SetDesignSize(PageWidth, StatusTop + 18 + StatusLines * 15 + PageMargin);
  AddLabel(ListTop - 20, PageMargin, 200, 'Connected devices', True);
  FList := TListView.Create(Self);
  FList.SetBounds(PageMargin, ListTop, PageWidth - 2 * PageMargin, ListHeight);
  FList.Anchors := StretchAcross;
  FList.AddColumn('Device', 170);
  FList.AddColumn('Link', 110);
  FList.AddColumn('PCIe', 120);
  FList.SpringColumn := 0;
  FList.OnChange := @ListChanged;
  FApproveButton := TButton.Create(Self);
  FApproveButton.Text := '&Allow PCIe...';
  FApproveButton.SetBounds(PageMargin, ButtonTop, ButtonWidth, ButtonHeight);
  FApproveButton.OnClick := @ApproveClicked;
  FApproveButton.Enabled := False;
  Caption := AddLabel(PolicyTop + 3, PageMargin, 165, 'When a device is &plugged in:');
  Caption.ShowsMnemonic := True;
  FPolicy := TComboBox.Create(Self);
  FPolicy.SetBounds(PolicyLeft, PolicyTop, PageWidth - PolicyLeft - PageMargin, 22);
  FPolicy.Anchors := StretchAcross;
  for Index := 0 to High(PolicyCaptions) do
    FPolicy.Items.Add(PolicyCaptions[Index]);
  FPolicy.OnChange := @PolicyChanged;
  FMeaning := AddLabel(MeaningTop, PageMargin + 8, PageWidth - 2 * PageMargin - 8, '');
  FMeaning.SetBounds(PageMargin + 8, MeaningTop, PageWidth - 2 * PageMargin - 8, 32);
  AddLabel(StatusTop - 4, PageMargin, 200, 'Host interfaces', True);
  FStatus := TLabel.Create(Self);
  FStatus.ShowsMnemonic := False;
  FStatus.SetBounds(PageMargin + 8, StatusTop + 14, PageWidth - 2 * PageMargin - 8, StatusLines * 15);
  FStatus.Anchors := StretchAcross;
  FStatus.WordWrap := True;
end;

function TUsb4Page.PageName: string;
begin
  Result := 'usb4';
end;

function TUsb4Page.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 'Devices';
end;

function PcieText(constref Router: TAbiUsb4Router; constref Snapshot: TUsb4Snapshot): string;
var
  Index: Integer;
begin
  for Index := 0 to High(Snapshot.Tunnels) do
    if (Snapshot.Tunnels[Index].Domain = Router.Domain) and (Snapshot.Tunnels[Index].Kind = Usb4TunnelPcie) and
       (Snapshot.Tunnels[Index].TargetRoute = Router.Route) then
      Exit('connected');
  if Router.PciePending <> 0 then
    Result := 'waits for approval'
  else if Router.PcieApproved <> 0 then
    Result := 'allowed'
  else
    Result := '-';
end;

procedure TUsb4Page.ShowDevices(constref Snapshot: TUsb4Snapshot);
var
  Index: Integer;
  Chosen: QWord;
  Router: TAbiUsb4Router;
begin
  Chosen := 0;
  if (FList.ItemIndex >= 0) and (FList.ItemIndex <= High(FUids)) then
    Chosen := FUids[FList.ItemIndex];
  FList.Clear;
  FUids := nil;
  FPending := nil;
  FNames := nil;
  for Index := 0 to High(Snapshot.Routers) do
  begin
    Router := Snapshot.Routers[Index];
    if Router.Depth = 0 then
      Continue;
    FList.AddRow([StringOfChar(' ', 2 * (Router.Depth - 1)) + Usb4RouterName(Router),
      Usb4LinkText(Router), PcieText(Router, Snapshot)]);
    SetLength(FUids, Length(FUids) + 1);
    FUids[High(FUids)] := Router.Uid;
    SetLength(FPending, Length(FPending) + 1);
    FPending[High(FPending)] := Router.PciePending <> 0;
    SetLength(FNames, Length(FNames) + 1);
    FNames[High(FNames)] := Usb4RouterName(Router);
  end;
  for Index := 0 to High(FUids) do
    if (Chosen <> 0) and (FUids[Index] = Chosen) then
      FList.ItemIndex := Index;
  ListChanged(nil);
end;

procedure TUsb4Page.ShowStatus(constref Snapshot: TUsb4Snapshot);
var
  Index: Integer;
  Lines: string;
  Domain: TAbiUsb4Domain;
begin
  Lines := '';
  for Index := 0 to High(Snapshot.Domains) do
  begin
    Domain := Snapshot.Domains[Index];
    Lines := Lines + Format('%.4x:%.4x at %.2x:%.2x.%d: %s; firmware handover %s (%s)', [Domain.VendorId,
      Domain.DeviceId, Domain.PciBus, Domain.PciDevice, Domain.PciFunction, Usb4DomainStateText(Domain.State),
      Usb4HandoverText(Domain.Handover), Usb4ControlsText(Domain.GrantedControls)]);
    if string(PChar(@Domain.StatusText[0])) <> '' then
      Lines := Lines + ' - ' + string(PChar(@Domain.StatusText[0]));
    Lines := Lines + #10;
  end;
  if Lines = '' then
    Lines := 'This computer has no USB4 or Thunderbolt host interface the system uses.'
  else
    Lines := Lines + Format('%d tunnel(s) up.', [Length(Snapshot.Tunnels)]);
  FStatus.Text := Lines;
end;

function SignatureOf(constref Snapshot: TUsb4Snapshot): string;
var
  Index: Integer;
begin
  Result := IntToStr(Length(Snapshot.Domains));
  for Index := 0 to High(Snapshot.Domains) do
    Result := Result + Format('/%d.%d', [Snapshot.Domains[Index].State, Snapshot.Domains[Index].Policy]);
  for Index := 0 to High(Snapshot.Routers) do
    Result := Result + Format('/%x.%d.%d', [Snapshot.Routers[Index].Uid, Snapshot.Routers[Index].PciePending,
      Snapshot.Routers[Index].PcieApproved]);
  for Index := 0 to High(Snapshot.Tunnels) do
    Result := Result + Format('/%d.%x.%d', [Snapshot.Tunnels[Index].Kind, Snapshot.Tunnels[Index].TargetRoute,
      Snapshot.Tunnels[Index].State]);
end;

procedure TUsb4Page.Refresh(Force: Boolean);
var
  Snapshot: TUsb4Snapshot;
  Signature: string;
begin
  Snapshot := ReadUsb4Snapshot;
  Signature := SignatureOf(Snapshot);
  if not Force and (Signature = FSignature) then
    Exit;
  FSignature := Signature;
  ShowDevices(Snapshot);
  ShowStatus(Snapshot);
end;

procedure TUsb4Page.ListChanged(Sender: TControl);
begin
  FApproveButton.Enabled := (FList.ItemIndex >= 0) and (FList.ItemIndex <= High(FPending)) and
    FPending[FList.ItemIndex];
end;

procedure TUsb4Page.PolicyChanged(Sender: TControl);
begin
  if (FPolicy.ItemIndex >= 0) and (FPolicy.ItemIndex <= High(PolicyChoices)) then
    FMeaning.Text := Usb4PolicyMeaning(PolicyChoices[FPolicy.ItemIndex]);
  ControlChanged(Sender);
end;

procedure TUsb4Page.LoadSettings;
var
  Snapshot: TUsb4Snapshot;
  Policy: LongWord;
  Index: LongInt;
begin
  Snapshot := ReadUsb4Snapshot;
  Policy := Usb4TunnelPolicyAsk;
  if Length(Snapshot.Domains) > 0 then
    Policy := Snapshot.Domains[0].Policy;
  FLoadedPolicy := 0;
  for Index := 0 to High(PolicyChoices) do
    if PolicyChoices[Index] = Policy then
      FLoadedPolicy := Index;
  FPolicy.ItemIndex := FLoadedPolicy;
  FMeaning.Text := Usb4PolicyMeaning(PolicyChoices[FLoadedPolicy]);
  Refresh(True);
end;

procedure TUsb4Page.ApproveClicked(Sender: TControl);
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Uid: QWord;
begin
  if (FList.ItemIndex < 0) or (FList.ItemIndex > High(FUids)) then
    Exit;
  Uid := FUids[FList.ItemIndex];
  if ShowMessageBox('Thunderbolt and USB4', 'A PCIe device can read and write this computer''s memory. ' +
    'Allow it only if you trust the device.'#10'Allow "' + FNames[FList.ItemIndex] + '" until it is unplugged?',
    MessageYesNo, SignWarning, Window) <> ResultYes then
    Exit;
  Request := NewSystemSettingsRequest(SystemRequestApproveUsb4Device);
  SetRequestText(Request.Text, Usb4UidText(Uid));
  Error := SendAsAdministrator(Window, Request);
  if Error = ErrorNone then
    Say('approved usb4 ' + Usb4UidText(Uid))
  else if Error <> ErrorInterrupted then
    ShowMessageBox('Thunderbolt and USB4', 'The device could not be allowed.'#10 + RefusalText(Error), MessageOk,
      SignError, Window);
  Refresh(True);
end;

function TUsb4Page.Apply: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Result := True;
  if (FPolicy.ItemIndex >= 0) and (FPolicy.ItemIndex <> FLoadedPolicy) then
  begin
    Request := NewSystemSettingsRequest(SystemRequestSetUsb4Policy);
    Request.PlatformValue := PolicyChoices[FPolicy.ItemIndex];
    Error := SendAsAdministrator(Window, Request);
    Result := Error = ErrorNone;
    if Result then
    begin
      FLoadedPolicy := FPolicy.ItemIndex;
      Say('applied usb4-policy ' + Usb4PolicyText(PolicyChoices[FLoadedPolicy]));
    end
    else if Error <> ErrorInterrupted then
      ShowMessageBox('Thunderbolt and USB4', 'The policy could not be changed.'#10 + RefusalText(Error),
        MessageOk, SignError, Window);
  end;
  if Result then
  begin
    inherited Apply;
    Refresh(True);
  end;
end;

procedure TUsb4Page.Tick;
begin
  Refresh(False);
end;

procedure TUsb4Page.TellPlaces;
begin
  SayControlPlace('usb4-devices', Window, FList);
  SayControlPlace('usb4-policy', Window, FPolicy);
  Say('usb4-status ' + StringReplace(FStatus.Text, #10, ' | ', [rfReplaceAll]));
end;

end.
