{ lclpaint: drawing with the LCL's TCanvas on FreePascalOS: a TPaintBox
  of shapes, pens, brushes, text and a bitmap, and a TCustomControl
  that is drawn on with the pointer and the keys (the freepascalos
  widget set). It tells what the user did on its standard output, so
  tests can follow it. }
program lclpaint;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, PaintForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TPaintForm, MainPaintForm);
  Application.Run;
end.
