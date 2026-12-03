{ The form of lclpaint: a TPaintBox showing what TCanvas draws (pens of
  every style and width, brushes, rectangles, rounded rectangles,
  ellipses, a polygon, arcs, pies and chords, text in several fonts, a
  gradient and a bitmap drawn in memory), and TSketch, a TCustomControl
  drawn on with the pointer (strokes) and moved about with the keys (a
  marker). Every action is told on the standard output
  ("lclpaint: ..."). }
unit PaintForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, StdCtrls, ExtCtrls, LCLType, LCLIntf;

type

  { TSketch: a control the LCL draws itself (a canvas control of the
    system): strokes made with the left button, a marker the arrow keys
    move, C clears. }

  TSketch = class(TCustomControl)
  private
    FStrokes: array of array of TPoint;
    FMarker: TPoint;
    FDrawing: Boolean;
    FOnTell: TGetStrProc;
    procedure Tell(const What: string);
  protected
    procedure Paint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
    procedure DoEnter; override;
    procedure DoExit; override;
  public
    constructor Create(AOwner: TComponent); override;
    procedure Clear;
    property OnTell: TGetStrProc read FOnTell write FOnTell;
  end;

  { TPaintForm }

  TPaintForm = class(TForm)
    Shapes: TPaintBox;
    BottomPanel: TPanel;
    ClearButton: TButton;
    HintLabel: TLabel;
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure ShapesPaint(Sender: TObject);
    procedure ClearButtonClick(Sender: TObject);
  private
    FSketch: TSketch;
    FPicture: TBitmap;
    procedure Tell(const What: string);
    procedure TellPlace(const ControlName: string; Control: TControl);
    procedure TellMapping;
    procedure MakePicture;
  end;

var
  MainPaintForm: TPaintForm;

implementation

{$R *.lfm}

procedure Say(const What: string);
begin
  WriteLn('lclpaint: ', What);
  Flush(Output);
end;

{ TSketch }

constructor TSketch.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  TabStop := True;
  Color := clWhite;
  FMarker := Types.Point(40, 40);
end;

procedure TSketch.Tell(const What: string);
begin
  if Assigned(FOnTell) then
    FOnTell(What);
end;

procedure TSketch.Clear;
begin
  FStrokes := nil;
  Invalidate;
  Tell('clear');
end;

procedure TSketch.Paint;
var
  Stroke, Index: Integer;
begin
  with Canvas do
  begin
    Brush.Color := clWhite;
    FillRect(ClientRect);
    { A grid of one pixel lines. }
    Pen.Width := 1;
    Pen.Style := psSolid;
    Pen.Color := $00E8E8E8;
    Index := 0;
    while Index < ClientWidth do
    begin
      Line(Index, 0, Index, ClientHeight);
      Inc(Index, 20);
    end;
    Index := 0;
    while Index < ClientHeight do
    begin
      Line(0, Index, ClientWidth, Index);
      Inc(Index, 20);
    end;
    Pen.Color := clNavy;
    Pen.Width := 3;
    for Stroke := 0 to High(FStrokes) do
      if Length(FStrokes[Stroke]) > 1 then
        Polyline(FStrokes[Stroke]);
    Brush.Color := clRed;
    Pen.Color := clMaroon;
    Pen.Width := 1;
    Ellipse(FMarker.X - 6, FMarker.Y - 6, FMarker.X + 6, FMarker.Y + 6);
    Brush.Style := bsClear;
    Font.Color := clGray;
    TextOut(6, ClientHeight - 22, Format('%d strokes', [Length(FStrokes)]));
    if Focused then
    begin
      Pen.Color := clHighlight;
      Pen.Style := psDot;
      Rectangle(1, 1, ClientWidth - 1, ClientHeight - 1);
    end;
  end;
end;

procedure TSketch.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited MouseDown(Button, Shift, X, Y);
  SetFocus;
  if Button <> mbLeft then
    Exit;
  FDrawing := True;
  SetLength(FStrokes, Length(FStrokes) + 1);
  SetLength(FStrokes[High(FStrokes)], 1);
  FStrokes[High(FStrokes)][0] := Types.Point(X, Y);
end;

procedure TSketch.MouseMove(Shift: TShiftState; X, Y: Integer);
var
  Count: Integer;
begin
  inherited MouseMove(Shift, X, Y);
  if not FDrawing then
    Exit;
  Count := Length(FStrokes[High(FStrokes)]);
  SetLength(FStrokes[High(FStrokes)], Count + 1);
  FStrokes[High(FStrokes)][Count] := Types.Point(X, Y);
  Invalidate;
end;

procedure TSketch.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited MouseUp(Button, Shift, X, Y);
  if not FDrawing then
    Exit;
  FDrawing := False;
  Tell(Format('stroke %d points to %d,%d', [Length(FStrokes[High(FStrokes)]), X, Y]));
  Invalidate;
end;

procedure TSketch.KeyDown(var Key: Word; Shift: TShiftState);
begin
  inherited KeyDown(Key, Shift);
  case Key of
    VK_LEFT: Dec(FMarker.X, 10);
    VK_RIGHT: Inc(FMarker.X, 10);
    VK_UP: Dec(FMarker.Y, 10);
    VK_DOWN: Inc(FMarker.Y, 10);
    VK_C:
      begin
        Clear;
        Key := 0;
        Exit;
      end;
  else
    Exit;
  end;
  Key := 0;
  Invalidate;
  Tell(Format('marker %d,%d', [FMarker.X, FMarker.Y]));
end;

procedure TSketch.DoEnter;
begin
  inherited DoEnter;
  Invalidate;
  Tell('focus sketch');
end;

procedure TSketch.DoExit;
begin
  inherited DoExit;
  Invalidate;
end;

{ TPaintForm }

procedure TPaintForm.Tell(const What: string);
begin
  Say(What);
  HintLabel.Caption := What;
end;

procedure TPaintForm.FormCreate(Sender: TObject);
begin
  FSketch := TSketch.Create(Self);
  FSketch.Parent := Self;
  FSketch.Align := alClient;
  FSketch.BorderStyle := bsSingle;
  FSketch.OnTell := @Tell;
  MakePicture;
end;

procedure TPaintForm.FormShow(Sender: TObject);
begin
  Say('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  TellPlace('sketch', FSketch);
  TellPlace('clear', ClearButton);
  TellMapping;
end;

{ What MM_LOMETRIC makes of 2.54 cm (an inch): the screen's DPI across,
  and as much upwards. }
procedure TPaintForm.TellMapping;
var
  Context: HDC;
  Corner: TPoint;
begin
  Context := GetDC(0);
  try
    SetMapMode(Context, MM_LOMETRIC);
    Corner := Types.Point(254, 254);
    LPtoDP(Context, Corner, 1);
    Say(Format('lometric 254 = %d,%d', [Corner.X, Corner.Y]));
  finally
    ReleaseDC(0, Context);
  end;
end;

{ Where a control is on the screen, for tests that point at it. }
procedure TPaintForm.TellPlace(const ControlName: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Say(Format('place %s %d %d %d %d', [ControlName, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

{ A bitmap drawn in memory (a memory device context), then copied onto
  the paint box. }
procedure TPaintForm.MakePicture;
var
  Index: Integer;
begin
  FPicture := TBitmap.Create;
  FPicture.SetSize(64, 48);
  with FPicture.Canvas do
  begin
    Brush.Color := clYellow;
    FillRect(0, 0, 64, 48);
    for Index := 0 to 5 do
    begin
      Pen.Color := RGBToColor(40 * Index, 0, 255 - 40 * Index);
      Line(0, Index * 8, 64, 48 - Index * 8);
    end;
    Brush.Style := bsClear;
    Font.Color := clBlack;
    TextOut(4, 16, 'bitmap');
  end;
end;

procedure TPaintForm.ShapesPaint(Sender: TObject);
const
  Styles: array[0..4] of TPenStyle = (psSolid, psDash, psDot, psDashDot, psDashDotDot);
var
  Index, Y: Integer;
  Star: array[0..9] of TPoint;
  Angle, Radius: Double;
begin
  with Shapes.Canvas do
  begin
    Brush.Color := clWhite;
    Brush.Style := bsSolid;
    Pen.Style := psSolid;
    Pen.Width := 1;
    Pen.Color := clSilver;
    Rectangle(0, 0, Shapes.Width, Shapes.Height);
    { Pens: styles and widths. }
    for Index := 0 to High(Styles) do
    begin
      Pen.Style := Styles[Index];
      Pen.Color := clBlack;
      Pen.Width := 1;
      Line(10, 12 + Index * 8, 130, 12 + Index * 8);
    end;
    Pen.Style := psSolid;
    for Index := 1 to 4 do
    begin
      Pen.Width := Index * 2;
      Pen.Color := RGBToColor(200 - Index * 40, 60, 40 * Index);
      Line(150, 10 + Index * 10, 280, 4 + Index * 12);
    end;
    { Brushes and shapes. }
    Pen.Width := 2;
    Pen.Color := clNavy;
    Brush.Color := clSkyBlue;
    Rectangle(10, 60, 70, 110);
    Brush.Color := clMoneyGreen;
    RoundRect(80, 60, 140, 110, 16, 16);
    Brush.Color := $0080C0FF;
    Ellipse(150, 60, 210, 110);
    Brush.Style := bsDiagCross;
    Brush.Color := clPurple;
    Rectangle(220, 60, 280, 110);
    Brush.Style := bsSolid;
    { A star: a polygon. }
    for Index := 0 to 9 do
    begin
      Angle := Index * Pi / 5 - Pi / 2;
      if Odd(Index) then
        Radius := 14
      else
        Radius := 30;
      Star[Index] := Types.Point(Round(45 + Radius * Cos(Angle)), Round(155 + Radius * Sin(Angle)));
    end;
    Pen.Width := 1;
    Pen.Color := clOlive;
    Brush.Color := clYellow;
    Polygon(Star);
    { Arcs, pies and chords. }
    Pen.Color := clMaroon;
    Pen.Width := 2;
    Arc(90, 125, 150, 185, 150, 155, 90, 125);
    Brush.Color := clRed;
    Pie(160, 125, 220, 185, 220, 155, 190, 125);
    Brush.Color := clLime;
    Chord(225, 125, 285, 185, 285, 175, 225, 135);
    { Text in fonts. }
    Brush.Style := bsClear;
    Y := 196;
    Font.Color := clBlack;
    Font.Size := 0;
    Font.Style := [];
    TextOut(10, Y, 'Default text');
    Font.Style := [fsBold];
    TextOut(130, Y, 'Bold');
    Font.Style := [fsItalic];
    TextOut(190, Y, 'Italic');
    Font.Style := [fsUnderline];
    TextOut(240, Y, 'Under');
    Font.Style := [];
    Font.Name := 'monospace';
    TextOut(10, Y + 20, 'Monospace 0123');
    Font.Name := 'default';
    Font.Size := 16;
    Font.Color := clTeal;
    TextOut(150, Y + 16, 'Large');
    Font.Size := 0;
    { A gradient and the bitmap. }
    GradientFill(Rect(10, 246, 140, 276), clNavy, clAqua, gdHorizontal);
    Draw(160, 236, FPicture);
    StretchDraw(Rect(230, 236, 290, 290), FPicture);
    { Turned text (TFont.Orientation, tenths of a degree). }
    Font.Color := clMaroon;
    Font.Orientation := 300;
    TextOut(14, 360, 'Turned 30');
    Font.Orientation := 900;
    TextOut(130, 370, 'Up');
    Font.Orientation := 0;
    { A map mode: MM_LOMETRIC, a tenth of a millimetre, y upwards: a
      square of one centimetre above the origin moved to (170, 365). }
    SetMapMode(Handle, MM_LOMETRIC);
    SetViewPortOrgEx(Handle, 170, 365, nil);
    Pen.Color := clGreen;
    Pen.Width := 1;
    Brush.Style := bsSolid;
    Brush.Color := clMoneyGreen;
    Rectangle(0, 0, 100, 100);
    Font.Color := clGreen;
    Brush.Style := bsClear;
    TextOut(110, 60, '1 cm');
    SetViewPortOrgEx(Handle, 0, 0, nil);
    SetMapMode(Handle, MM_TEXT);
  end;
end;

procedure TPaintForm.ClearButtonClick(Sender: TObject);
begin
  FSketch.Clear;
end;

end.
