{ lclsynedit: SynEdit, the editor of the Lazarus IDE, on FreePascalOS
  (the freepascalos widget set): Pascal highlighting, the folding
  gutter, line numbers, selection, typing, scrolling, the caret and the
  clipboard. It tells what the user did on its standard output, so
  tests can follow it. }
program lclsynedit;

{$mode objfpc}{$H+}

uses
  Interfaces, Forms, EditorForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TEditorForm, MainEditorForm);
  Application.Run;
end.
