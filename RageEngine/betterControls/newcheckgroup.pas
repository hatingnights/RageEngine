unit newCheckGroup;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, ExtCtrls;

type
  TNewCheckGroup=class(TCheckGroup)
  private
  protected
    procedure ChildHandlesCreated; override;
  public
  end;


implementation

uses windows, betterControls, ragechoice;


procedure TNewCheckGroup.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  if ShouldAppsUseDarkMode() then
    RageChoiceGroup(self);
end;


end.

