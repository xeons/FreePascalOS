{ lclcontrols: a form of the LCL's standard controls on FreePascalOS's
  own controls (the freepascalos widget set). It tells what the user did
  on its standard output, so tests can follow it. }
program lclcontrols;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, MainForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TControlsForm, ControlsForm);
  Application.Run;
end.
