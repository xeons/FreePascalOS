{ lclpages: the LCL's common controls on FreePascalOS's own controls (the
  freepascalos widget set): a page control whose pages hold a list view,
  a tree view and a page of values (progress bar, track bar, calendar,
  up-down), with a tool bar and a status bar. It tells what the user did
  on its standard output, so tests can follow it. }
program lclpages;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, PagesForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TPagesForm, MainPagesForm);
  Application.Run;
end.
