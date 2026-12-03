{ The MDI form of lclmdi: File > New child (Ctrl+N) makes a child form
  holding a memo, Window > Cascade, Tile, Next (Ctrl+F6) and Arrange
  icons arrange them, and the status line names the active child. Every
  change is told on the standard output ("lclmdi: ..."). }
unit MdiMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, StdCtrls, ExtCtrls, Menus;

type

  { TMdiForm }

  TMdiForm = class(TForm)
    MainMenu: TMainMenu;
    FileMenu: TMenuItem;
    NewItem: TMenuItem;
    CloseItem: TMenuItem;
    FileLine: TMenuItem;
    ExitItem: TMenuItem;
    WindowMenu: TMenuItem;
    CascadeItem: TMenuItem;
    TileItem: TMenuItem;
    NextItem: TMenuItem;
    ArrangeItem: TMenuItem;
    StatusPanel: TPanel;
    procedure FormShow(Sender: TObject);
    procedure NewItemClick(Sender: TObject);
    procedure CloseItemClick(Sender: TObject);
    procedure ExitItemClick(Sender: TObject);
    procedure CascadeItemClick(Sender: TObject);
    procedure TileItemClick(Sender: TObject);
    procedure NextItemClick(Sender: TObject);
    procedure ArrangeItemClick(Sender: TObject);
  private
    FMade: Integer;
    procedure ChildActivated(Sender: TObject);
    procedure ChildClosed(Sender: TObject; var CloseAction: TCloseAction);
    procedure TellPlace(const Title: string; Control: TControl);
  public
    procedure Tell(const What: string);
  end;

var
  MdiForm: TMdiForm;

implementation

{$R *.lfm}

{ TMdiForm }

procedure TMdiForm.Tell(const What: string);
begin
  WriteLn('lclmdi: ', What);
  Flush(Output);
end;

{ Where a control is on the screen, for tests that point at it. }
procedure TMdiForm.TellPlace(const Title: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Tell(Format('place %s %d %d %d %d', [Title, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

procedure TMdiForm.FormShow(Sender: TObject);
begin
  Tell('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  TellPlace('client', Self);
end;

procedure TMdiForm.NewItemClick(Sender: TObject);
var
  Child: TForm;
  Memo: TMemo;
begin
  Inc(FMade);
  Child := TForm.CreateNew(Self);
  Child.FormStyle := fsMDIChild;
  Child.Caption := 'Document ' + IntToStr(FMade);
  Child.Width := 260;
  Child.Height := 160;
  Child.OnActivate := @ChildActivated;
  Child.OnClose := @ChildClosed;
  Memo := TMemo.Create(Child);
  Memo.Parent := Child;
  Memo.Align := alClient;
  Memo.Lines.Text := 'This is ' + Child.Caption + '.';
  Child.Show;
  Tell('new ' + Child.Caption + ' children ' + IntToStr(MDIChildCount));
end;

procedure TMdiForm.CloseItemClick(Sender: TObject);
begin
  if ActiveMDIChild <> nil then
    ActiveMDIChild.Close;
end;

procedure TMdiForm.ExitItemClick(Sender: TObject);
begin
  Tell('exit');
  Close;
end;

procedure TMdiForm.CascadeItemClick(Sender: TObject);
begin
  Cascade;
  Tell('cascade');
end;

procedure TMdiForm.TileItemClick(Sender: TObject);
begin
  Tile;
  Tell('tile');
end;

procedure TMdiForm.NextItemClick(Sender: TObject);
begin
  Next;
  if ActiveMDIChild <> nil then
    Tell('next ' + ActiveMDIChild.Caption);
end;

procedure TMdiForm.ArrangeItemClick(Sender: TObject);
begin
  ArrangeIcons;
  Tell('arrange');
end;

procedure TMdiForm.ChildActivated(Sender: TObject);
begin
  StatusPanel.Caption := 'Active: ' + TForm(Sender).Caption;
  Tell('active ' + TForm(Sender).Caption);
end;

procedure TMdiForm.ChildClosed(Sender: TObject; var CloseAction: TCloseAction);
begin
  { MDI children are minimized when closed unless told otherwise. }
  CloseAction := caFree;
  Tell('closed ' + TForm(Sender).Caption);
end;

end.
