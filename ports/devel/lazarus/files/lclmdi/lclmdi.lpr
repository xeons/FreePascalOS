{ lclmdi: an LCL MDI program on FreePascalOS: the MDI form's children
  are the system's own MDI children (Controls.MdiArea) inside its
  window. It tells what happens on its standard output, so tests can
  follow it. }
program lclmdi;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, MdiMain;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TMdiForm, MdiForm);
  Application.Run;
end.
