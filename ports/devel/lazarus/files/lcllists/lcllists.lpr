{ lcllists: the LCL's lists beyond the plain ones on FreePascalOS's own
  controls (the freepascalos widget set): an owner-drawn list box with
  items of their own heights, a list box in columns, one wider than
  itself, an owner-drawn combo box of varying heights, a check list with
  a header and a disabled item that keeps its checks when sorted, and a
  memo's lines added, inserted and deleted. It tells what the user did
  on its standard output, so tests can follow it. }
program lcllists;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, ListsForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TListsForm, MainListsForm);
  Application.Run;
end.
