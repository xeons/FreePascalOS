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
  The folder browser: choosing a folder from a tree (a program asking
  where to extract, which folder to show as a slideshow, where a
  project goes).

    Choose the folder to extract into:            (the program's text)
    /home/user/Downloads                         (the status: the folder
    +------------------------------------------+  chosen, or the
    | Desktop                                  |  program's, StatusText)
    |   Home                                   |
    |   Documents                              |
    |   Computer                               |
    |     System (ram0)                        |
    |       [+] home ...                       |
    |   Network                                |
    +------------------------------------------+
    Folder: [Downloads                       ]   (ShowEditBox)
    [Make New Folder]              [ OK ] [Cancel]                //

  Folders open with their box (their subfolders read the first time,
  hidden ones only when the system shows them); the start folder is
  opened down to and chosen. RootFolder, when set, is the tree's only
  top: nothing above it can be chosen. Make New Folder makes "New
  folder" (numbered when taken) in the folder chosen and lets the user
  name it at once, in place. The edit box shows the folder chosen's
  name; a name typed there is taken relative to the folder chosen (or
  as an absolute path), and must exist (unless AllowNewPath, which
  makes it). OK is only enabled on a folder (not on Computer or
  Network). The dialog can be resized (its frame, the size grip) and
  remembers its size for each program.

  OnSelectionChange runs whenever another folder is chosen, so a
  program can set StatusText or OkEnabled as it sees fit.
}
unit Controls.FolderBrowser;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.EditBox,
  Controls.Buttons,
  Controls.TreeView,
  Controls.ImageList,
  Controls.ListEditing,
  Controls.SizeGrip,
  Controls.CommonDialogs;

type
  TFolderBrowserDialog = class(TCommonDialog)
  private
    FPrompt: TLabel;
    FStatus: TLabel;
    FTree: TTreeView;
    FImages: TImageList;
    FEditLabel: TLabel;
    FEdit: TEditBox;
    FNewFolderButton: TButton;
    FSizeGrip: TSizeGrip;
    FEditor: TCaptionEditor;
    FEditedNode: TTreeNode;
    FRootFolder: string;
    FPath: string;
    FShowsEditBox: Boolean;
    FShowsStatus: Boolean;
    FShowsNewFolderButton: Boolean;
    FAllowNewPath: Boolean;
    FShowHidden: Boolean;
    FStatusFollowsChoice: Boolean;
    FFolders: array of string;
    FOnSelectionChange: TCommonDialogEvent;
    procedure BuildTree;
    function AddFolderNode(Parent: TTreeNode; const Caption, Folder, AIconName: string): TTreeNode;
    procedure FillChildren(Node: TTreeNode);
    function FolderOf(Node: TTreeNode): string;
    function NodeOfFolder(const Folder: string): TTreeNode;
    procedure TreeExpanded(Sender: TTreeView; Node: TTreeNode);
    procedure TreeChanged(Sender: TControl);
    procedure TreeActivated(Sender: TTreeView; Node: TTreeNode);
    procedure NewFolderClicked(Sender: TControl);
    procedure EditorFinished(Sender: TCaptionEditor; Accepted: Boolean);
    procedure RefreshPressed(Window: TControlWindow);
    procedure ArrangeControls;
    procedure SetPrompt(const Value: string);
    function GetPrompt: string;
    procedure SetStatusText(const Value: string);
    function GetStatusText: string;
    procedure SetShowsEditBox(Value: Boolean);
    procedure SetShowsStatus(Value: Boolean);
    procedure SetShowsNewFolderButton(Value: Boolean);
    procedure SetRootFolder(const Value: string);
    function GetOkEnabled: Boolean;
    procedure SetOkEnabled(Value: Boolean);
  protected
    procedure Resized; override;
    procedure Showing; override;
    function Accept: Boolean; override;
  public
    { Prompt: the text above the tree; StartFolder: chosen at first
      ('' for the folder this program last chose). }
    constructor CreateFolderBrowser(const ATitle, APrompt, StartFolder: string);
    destructor Destroy; override;
    { Opens the tree down to Folder and chooses it; False if it is not
      in the tree (below RootFolder). }
    function ChooseFolder(const Folder: string): Boolean;
    { The folder chosen, once OK ended the dialog. }
    property Path: string read FPath;
    property Prompt: string read GetPrompt write SetPrompt;
    { The line under the prompt (the folder chosen unless set). }
    property StatusText: string read GetStatusText write SetStatusText;
    property ShowStatus: Boolean read FShowsStatus write SetShowsStatus;
    property ShowEditBox: Boolean read FShowsEditBox write SetShowsEditBox;
    property ShowNewFolderButton: Boolean read FShowsNewFolderButton write SetShowsNewFolderButton;
    { A path typed in the edit box that does not exist is made. }
    property AllowNewPath: Boolean read FAllowNewPath write FAllowNewPath;
    { The tree's top ('' for the whole: Desktop, Computer, Network). }
    property RootFolder: string read FRootFolder write SetRootFolder;
    property OkEnabled: Boolean read GetOkEnabled write SetOkEnabled;
    property Tree: TTreeView read FTree;
    property EditBox: TEditBox read FEdit;
    property NewFolderButton: TButton read FNewFolderButton;
    property OnSelectionChange: TCommonDialogEvent read FOnSelectionChange write FOnSelectionChange;
  end;

{ Shows the folder browser at StartFolder with its edit box; True and
  the folder chosen. }
function BrowseForFolder(const Title, StartFolder: string; out Path: string): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Windowing.Connection,
  Controls.Keys,
  Controls.Dialogs,
  Controls.IconTheme,
  Controls.MessageBoxes,
  Controls.FileNames,
  Controls.FolderListing,
  Controls.StandardPlaces,
  Controls.FileDialogSettings;

const
  BrowserWidth = 360;
  BrowserHeight = 400;
  BrowserMinimumWidth = 300;
  BrowserMinimumHeight = 300;
  RowHeight = 23;
  WideButtonWidth = 120;
  NewFolderBaseName = 'New folder';

constructor TFolderBrowserDialog.CreateFolderBrowser(const ATitle, APrompt, StartFolder: string);
var
  Memory: TFileDialogMemory;
  Start: string;
begin
  Memory := RecallFileDialog(FileViewList);
  inherited CreateResizableDialog(ATitle, BrowserWidth, BrowserHeight);
  SetSizeLimits(BrowserMinimumWidth, BrowserMinimumHeight, 0, 0);
  FShowHidden := ShowsHiddenItems;
  FShowsStatus := True;
  FShowsNewFolderButton := True;
  FStatusFollowsChoice := True;
  FPrompt := TLabel.Create(Root);
  FPrompt.Text := APrompt;
  FPrompt.ShowsMnemonic := False;
  FPrompt.WordWrap := True;
  FStatus := TLabel.Create(Root);
  FStatus.ShowsMnemonic := False;
  FImages := TImageList.Create(16, 16);
  FTree := TTreeView.Create(Root);
  FTree.Images := FImages;
  FTree.OnExpandChanged := @TreeExpanded;
  FTree.OnChange := @TreeChanged;
  FTree.OnActivate := @TreeActivated;
  FEditor := TCaptionEditor.Create(FTree);
  FEditor.Visible := False;
  FEditor.OnFinished := @EditorFinished;
  FEditLabel := TLabel.Create(Root);
  FEditLabel.Text := 'F&older:';
  FEdit := TEditBox.Create(Root);
  FEditLabel.Visible := False;
  FEdit.Visible := False;
  FNewFolderButton := TButton.Create(Root);
  FNewFolderButton.Text := '&Make New Folder';
  FNewFolderButton.OnClick := @NewFolderClicked;
  AddOkAndCancel(BrowserWidth, BrowserHeight);
  OkButton.Anchors := [];
  CancelButton.Anchors := [];
  FSizeGrip := TSizeGrip.Create(Root);
  FSizeGrip.MinimumWidth := BrowserMinimumWidth;
  FSizeGrip.MinimumHeight := BrowserMinimumHeight;
  AddAccelerator(KeyF5, 0, @RefreshPressed);
  if (Memory.Width >= BrowserMinimumWidth) and (Memory.Height >= BrowserMinimumHeight) then
    SetClientSize(Memory.Width, Memory.Height);
  ArrangeControls;
  BuildTree;
  Start := StartFolder;
  if Start = '' then
    Start := Memory.Folder;
  if (Start = '') or not ChooseFolder(CleanPath(Start)) then
    ChooseFolder(HomeFolder);
end;

destructor TFolderBrowserDialog.Destroy;
begin
  if (ClientWidth <> BrowserWidth) or (ClientHeight <> BrowserHeight) then
    RememberFileDialogSize(ClientWidth, ClientHeight);
  inherited Destroy;
  FImages.Free;
end;

{ --- Layout ---------------------------------------------------------------------------------- }

procedure TFolderBrowserDialog.ArrangeControls;
var
  Width: LongInt;
  Height: LongInt;
  Top: LongInt;
  Bottom: LongInt;
  PromptHeight: LongInt;
begin
  Width := ClientWidth;
  Height := ClientHeight;
  if FSizeGrip = nil then
    Exit;
  PromptHeight := FPrompt.WrappedHeight(Width - 2 * DialogMargin);
  if (FPrompt.Text = '') then
    PromptHeight := 0;
  FPrompt.Visible := PromptHeight > 0;
  FPrompt.SetBounds(DialogMargin, DialogMargin, Width - 2 * DialogMargin, PromptHeight);
  Top := DialogMargin + PromptHeight;
  if PromptHeight > 0 then
    Inc(Top, 4);
  FStatus.Visible := FShowsStatus;
  if FShowsStatus then
  begin
    FStatus.SetBounds(DialogMargin, Top, Width - 2 * DialogMargin, 18);
    Inc(Top, 22);
  end;
  Bottom := Height - DialogMargin - DialogButtonHeight - DialogMargin;
  FEditLabel.Visible := FShowsEditBox;
  FEdit.Visible := FShowsEditBox;
  if FShowsEditBox then
  begin
    FEditLabel.SetBounds(DialogMargin, Bottom - RowHeight, 50, RowHeight);
    FEdit.SetBounds(DialogMargin + 50, Bottom - RowHeight, Width - 2 * DialogMargin - 50, RowHeight);
    Bottom := Bottom - RowHeight - 6;
  end;
  FTree.SetBounds(DialogMargin, Top, Width - 2 * DialogMargin, Bottom - Top);
  FNewFolderButton.Visible := FShowsNewFolderButton;
  FNewFolderButton.SetBounds(DialogMargin, Height - DialogMargin - DialogButtonHeight, WideButtonWidth,
    DialogButtonHeight);
  CancelButton.SetBounds(Width - DialogMargin - SizeGripSize - DialogButtonWidth, Height - DialogMargin -
    DialogButtonHeight, DialogButtonWidth, DialogButtonHeight);
  OkButton.SetBounds(Width - DialogMargin - SizeGripSize - 2 * DialogButtonWidth - DialogButtonGap, Height -
    DialogMargin - DialogButtonHeight, DialogButtonWidth, DialogButtonHeight);
  FSizeGrip.SetBounds(Width - SizeGripSize, Height - SizeGripSize, SizeGripSize, SizeGripSize);
  FSizeGrip.BringToFront;
end;

procedure TFolderBrowserDialog.Resized;
begin
  inherited Resized;
  ArrangeControls;
end;

procedure TFolderBrowserDialog.Showing;
begin
  if FShowsEditBox then
  begin
    FocusControl(FEdit);
    FEdit.SelectAll;
  end
  else
    FocusControl(FTree);
  inherited Showing;
end;

{ --- The tree -------------------------------------------------------------------------------- }

function TFolderBrowserDialog.AddFolderNode(Parent: TTreeNode; const Caption, Folder, AIconName: string): TTreeNode;
var
  Image: LongInt;
begin
  if Parent = nil then
    Result := FTree.AddRoot(Caption)
  else
    Result := Parent.Add(Caption);
  Image := AddThemeIcon(FImages, AIconName);
  if Image >= 0 then
    Result.ImageIndex := Image;
  { Data: the folder's place in FFolders, plus one (nil: no folder). }
  if Folder = '' then
    Result.Data := nil
  else
  begin
    SetLength(FFolders, Length(FFolders) + 1);
    FFolders[High(FFolders)] := Folder;
    Result.Data := Pointer(PtrUInt(Length(FFolders)));
    Result.MayHaveChildren := True;
  end;
end;

function TFolderBrowserDialog.FolderOf(Node: TTreeNode): string;
begin
  if (Node = nil) or (Node.Data = nil) then
    Result := ''
  else
    Result := FFolders[PtrUInt(Node.Data) - 1];
end;

procedure TFolderBrowserDialog.BuildTree;
var
  Desktop: TTreeNode;
  Computer: TTreeNode;
  Volumes: TVolumePlaces;
  Index: LongInt;
  Icon: string;
  HasRoot: Boolean;
begin
  FTree.Clear;
  FFolders := nil;
  if FRootFolder <> '' then
  begin
    Icon := PlaceIconOfFolder(FRootFolder);
    if Icon = '' then
      Icon := 'folder';
    if FRootFolder = '/' then
      AddFolderNode(nil, '/', '/', 'drive')
    else
      AddFolderNode(nil, LastPartOf(FRootFolder), FRootFolder, Icon);
    FTree.Selected := FTree.VisibleNode(0);
    Exit;
  end;
  Desktop := AddFolderNode(nil, 'Desktop', StandardFolderPath(FolderDesktop), 'folder-desktop');
  { Desktop's own folders are below its standard places. }
  Desktop.MayHaveChildren := False;
  if HomeFolder <> '/' then
    AddFolderNode(Desktop, 'Home', HomeFolder, 'home');
  AddFolderNode(Desktop, 'Documents', StandardFolderPath(FolderDocuments), 'folder-documents');
  Computer := AddFolderNode(Desktop, ComputerPlaceName, '', 'computer');
  Volumes := VolumePlaces;
  HasRoot := False;
  for Index := 0 to High(Volumes) do
    if Volumes[Index].MountPoint <> '' then
    begin
      AddFolderNode(Computer, Volumes[Index].Caption, Volumes[Index].MountPoint, Volumes[Index].IconName);
      HasRoot := HasRoot or (Volumes[Index].MountPoint = '/');
    end;
  { Every folder is reachable: the root when no volume is mounted there. }
  if not HasRoot then
    AddFolderNode(Computer, '/', '/', 'drive');
  AddFolderNode(Desktop, NetworkPlaceName, '', 'network');
  Desktop.Expanded := True;
  Computer.Expanded := True;
end;

{ Reads Node's subfolders into it, the first time it is opened. }
procedure TFolderBrowserDialog.FillChildren(Node: TTreeNode);
var
  Folder: string;
  Entries: TFolderEntries;
  Index: LongInt;
  Child: TTreeNode;
  Icon: string;
begin
  Folder := FolderOf(Node);
  if (Folder = '') or (Node.Count > 0) or not Node.MayHaveChildren then
    Exit;
  Node.MayHaveChildren := False;
  if not ReadFolder(Folder, Entries) then
    Exit;
  for Index := 0 to High(Entries) do
    if Entries[Index].IsFolder and (FShowHidden or not Entries[Index].IsHidden) then
    begin
      Icon := PlaceIconOfFolder(CombinePath(Folder, Entries[Index].Name));
      if Icon = '' then
        Icon := 'folder';
      Child := AddFolderNode(Node, Entries[Index].Name, CombinePath(Folder, Entries[Index].Name), Icon);
      Child.MayHaveChildren := True;
    end;
end;

procedure TFolderBrowserDialog.TreeExpanded(Sender: TTreeView; Node: TTreeNode);
begin
  if Node.Expanded then
    FillChildren(Node);
end;

{ The node of Folder among Parent's children (read if need be), or nil. }
function ChildOfFolder(Dialog: TFolderBrowserDialog; Parent: TTreeNode; const Folder: string): TTreeNode;
var
  Index: LongInt;
begin
  for Index := 0 to Parent.Count - 1 do
    if Dialog.FolderOf(Parent[Index]) = Folder then
      Exit(Parent[Index]);
  Result := nil;
end;

{ The deepest node whose folder holds Folder, opened down to it. }
function TFolderBrowserDialog.NodeOfFolder(const Folder: string): TTreeNode;
var
  Best: TTreeNode;
  BestLength: LongInt;
  Index: LongInt;
  Node: TTreeNode;
  Candidate: string;
  Rest: string;
  Part: string;
  Slash: LongInt;
  Below: TTreeNode;

  procedure Consider(Each: TTreeNode);
  var
    Child: LongInt;
    Path: string;
  begin
    Path := FolderOf(Each);
    if (Path <> '') and ((Folder = Path) or (Path = '/') or (Copy(Folder, 1, Length(Path) + 1) = Path + '/')) and
       (Length(Path) > BestLength) then
    begin
      Best := Each;
      BestLength := Length(Path);
    end;
    { The standard places and the volumes; not every folder read. }
    for Child := 0 to Each.Count - 1 do
      if Each.Depth < 2 then
        Consider(Each[Child]);
  end;

begin
  Best := nil;
  BestLength := -1;
  for Index := 0 to FTree.VisibleCount - 1 do
    if FTree.VisibleNode(Index).Depth = 0 then
      Consider(FTree.VisibleNode(Index));
  if Best = nil then
    Exit(nil);
  { Down from there, part by part. }
  Node := Best;
  Candidate := FolderOf(Best);
  if Candidate = '/' then
    Rest := Copy(Folder, 2, Length(Folder))
  else
    Rest := Copy(Folder, Length(Candidate) + 2, Length(Folder));
  while Rest <> '' do
  begin
    Slash := Pos('/', Rest);
    if Slash = 0 then
    begin
      Part := Rest;
      Rest := '';
    end
    else
    begin
      Part := Copy(Rest, 1, Slash - 1);
      Rest := Copy(Rest, Slash + 1, Length(Rest));
    end;
    Candidate := CombinePath(Candidate, Part);
    FillChildren(Node);
    Below := ChildOfFolder(Self, Node, Candidate);
    if Below = nil then
      Exit(nil);
    Node.Expanded := True;
    Node := Below;
  end;
  Result := Node;
end;

function TFolderBrowserDialog.ChooseFolder(const Folder: string): Boolean;
var
  Node: TTreeNode;
  Parent: TTreeNode;
begin
  Node := NodeOfFolder(Folder);
  Result := Node <> nil;
  if not Result then
    Exit;
  { (The tree's own hidden root above the top nodes has a depth of -1.) }
  Parent := Node.Parent;
  while (Parent <> nil) and (Parent.Depth >= 0) do
  begin
    Parent.Expanded := True;
    Parent := Parent.Parent;
  end;
  FTree.Selected := Node;
  TreeChanged(FTree);
end;

{ What the edit box says for Folder: its own name (a volume's node
  shows the volume's caption instead), "/" for the root. }
function FolderName(const Folder: string): string;
begin
  if Folder = '/' then
    Result := '/'
  else
    Result := LastPartOf(Folder);
end;

procedure TFolderBrowserDialog.TreeChanged(Sender: TControl);
var
  Folder: string;
begin
  Folder := FolderOf(FTree.Selected);
  OkButton.Enabled := Folder <> '';
  FNewFolderButton.Enabled := Folder <> '';
  if FStatusFollowsChoice then
    FStatus.Text := Folder;
  FEdit.Text := FolderName(Folder);
  if Assigned(FOnSelectionChange) then
    FOnSelectionChange(Self);
end;

procedure TFolderBrowserDialog.TreeActivated(Sender: TTreeView; Node: TTreeNode);
begin
  { A folder without subfolders: as OK. }
  if (FolderOf(Node) <> '') and Accept then
    EndModal(ResultOk);
end;

procedure TFolderBrowserDialog.RefreshPressed(Window: TControlWindow);
var
  Folder: string;
begin
  Folder := FolderOf(FTree.Selected);
  BuildTree;
  if (Folder = '') or not ChooseFolder(Folder) then
    ChooseFolder(HomeFolder);
end;

{ --- Making a folder ------------------------------------------------------------------------- }

procedure TFolderBrowserDialog.NewFolderClicked(Sender: TControl);
var
  Parent: string;
  Name: string;
  Number: LongInt;
  Node: TTreeNode;
  Index: LongInt;
begin
  Parent := FolderOf(FTree.Selected);
  if Parent = '' then
    Exit;
  Name := NewFolderBaseName;
  Number := 1;
  while PathExists(PChar(CombinePath(Parent, Name))) do
  begin
    Inc(Number);
    Name := NewFolderBaseName + ' (' + IntToStr(Number) + ')';
  end;
  if CreateDirectory(PChar(CombinePath(Parent, Name))) <> ErrorNone then
  begin
    ShowMessageBox(Title, 'A new folder cannot be made in ' + Parent + '.', MessageOk, SignWarning, Self);
    Exit;
  end;
  { Read again, so the new folder shows among the others. }
  Node := FTree.Selected;
  FTree.DeleteChildren(Node);
  Node.MayHaveChildren := True;
  FillChildren(Node);
  Node.Expanded := True;
  if not ChooseFolder(CombinePath(Parent, Name)) then
    Exit;
  { Named at once, in place. }
  FEditedNode := FTree.Selected;
  for Index := 0 to FTree.VisibleCount - 1 do
    if FTree.VisibleNode(Index) = FEditedNode then
    begin
      FEditor.SetBounds(Unscaled(FTree.NodeTextLeft(FEditedNode)) - 2,
        Unscaled(FTree.RowMiddle(Index)) - RowHeight div 2, 200, RowHeight);
      FEditor.Visible := True;
      FEditor.StartEditing(Name, False);
      Break;
    end;
end;

procedure TFolderBrowserDialog.EditorFinished(Sender: TCaptionEditor; Accepted: Boolean);
var
  OldPath: string;
  NewName: string;
  NewPath: string;
begin
  FEditor.Visible := False;
  if FEditedNode = nil then
    Exit;
  OldPath := FolderOf(FEditedNode);
  FEditedNode := nil;
  NewName := Trim(FEditor.Text);
  if not Accepted or (NewName = '') or (NewName = LastPartOf(OldPath)) then
  begin
    FocusControl(FTree);
    Exit;
  end;
  NewPath := CombinePath(ParentFolderOf(OldPath), NewName);
  if (Pos('/', NewName) > 0) or PathExists(PChar(NewPath)) or
     (RenamePath(PChar(OldPath), PChar(NewPath)) <> ErrorNone) then
  begin
    ShowMessageBox(Title, 'The folder cannot be named ' + NewName + '.', MessageOk, SignWarning, Self);
    FocusControl(FTree);
    Exit;
  end;
  { The parent read again, the renamed folder chosen. }
  FTree.Selected.Parent.MayHaveChildren := True;
  FTree.DeleteChildren(FTree.Selected.Parent);
  ChooseFolder(NewPath);
  FocusControl(FTree);
end;

{ --- Taking it ------------------------------------------------------------------------------- }

function TFolderBrowserDialog.Accept: Boolean;
var
  Chosen: string;
  Typed: string;
  Base: string;
begin
  Result := False;
  if FEditor.Visible then
  begin
    FEditor.StopEditing(True);
    Exit;
  end;
  Base := FolderOf(FTree.Selected);
  Chosen := Base;
  if FShowsEditBox then
  begin
    Typed := Trim(FEdit.Text);
    { The chosen folder's own name: the folder itself. }
    if (Typed <> '') and (Typed <> FolderName(Base)) then
    begin
      if Base = '' then
        Base := HomeFolder;
      Chosen := CombinePath(Base, Typed);
    end;
  end;
  if Chosen = '' then
    Exit;
  if not IsDirectory(PChar(Chosen)) then
  begin
    if FAllowNewPath and (CreateDirectory(PChar(Chosen)) = ErrorNone) then
      { Made. }
    else
    begin
      ShowMessageBox(Title, 'The folder ' + Chosen + ' does not exist.', MessageOk, SignWarning, Self);
      Exit;
    end;
  end;
  FPath := Chosen;
  RememberFileDialogFolder(Chosen);
  Result := True;
end;

{ --- Properties ------------------------------------------------------------------------------ }

procedure TFolderBrowserDialog.SetPrompt(const Value: string);
begin
  FPrompt.Text := Value;
  ArrangeControls;
end;

function TFolderBrowserDialog.GetPrompt: string;
begin
  Result := FPrompt.Text;
end;

procedure TFolderBrowserDialog.SetStatusText(const Value: string);
begin
  FStatusFollowsChoice := False;
  FStatus.Text := Value;
end;

function TFolderBrowserDialog.GetStatusText: string;
begin
  Result := FStatus.Text;
end;

procedure TFolderBrowserDialog.SetShowsEditBox(Value: Boolean);
begin
  FShowsEditBox := Value;
  ArrangeControls;
end;

procedure TFolderBrowserDialog.SetShowsStatus(Value: Boolean);
begin
  FShowsStatus := Value;
  ArrangeControls;
end;

procedure TFolderBrowserDialog.SetShowsNewFolderButton(Value: Boolean);
begin
  FShowsNewFolderButton := Value;
  ArrangeControls;
end;

procedure TFolderBrowserDialog.SetRootFolder(const Value: string);
var
  Chosen: string;
begin
  Chosen := FolderOf(FTree.Selected);
  if Value = '' then
    FRootFolder := ''
  else
    FRootFolder := CleanPath(Value);
  BuildTree;
  if (Chosen = '') or not ChooseFolder(Chosen) then
    if FRootFolder <> '' then
      ChooseFolder(FRootFolder)
    else
      ChooseFolder(HomeFolder);
end;

function TFolderBrowserDialog.GetOkEnabled: Boolean;
begin
  Result := OkButton.Enabled;
end;

procedure TFolderBrowserDialog.SetOkEnabled(Value: Boolean);
begin
  OkButton.Enabled := Value;
end;

function BrowseForFolder(const Title, StartFolder: string; out Path: string): Boolean;
var
  Dialog: TFolderBrowserDialog;
begin
  Path := '';
  Dialog := TFolderBrowserDialog.CreateFolderBrowser(Title, 'Choose a folder:', StartFolder);
  try
    Dialog.ShowEditBox := True;
    Result := Dialog.Execute;
    if Result then
      Path := Dialog.Path;
  finally
    Dialog.Free;
  end;
end;

end.
