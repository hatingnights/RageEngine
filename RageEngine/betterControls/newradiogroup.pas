unit newRadioGroup;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, ExtCtrls;

type
  TNewRadioGroup=class(TRadioGroup)
  private
  protected
    procedure ChildHandlesCreated; override;
  public
  end;


implementation

uses betterControls, ragechoice;


procedure TNewRadioGroup.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  if ShouldAppsUseDarkMode() then
    RageChoiceGroup(self);
end;


end.
