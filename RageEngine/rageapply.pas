unit rageapply;

{ Applies the settings model to the running program. Called at startup and
  whenever the user confirms the Settings dialog. }

{$mode objfpc}{$H+}

interface

procedure ApplyRageSettings;

implementation

uses
  ragesettings, mcpcore, mcpaccess, mcpserver;

procedure ApplyRageSettings;
begin
  LimitAudit := Integer(AppSettings.GetInt('logging.audit_entries'));
  LimitBookmarks := Integer(AppSettings.GetInt('workspace.max_bookmarks'));
  LimitSnapshots := Integer(AppSettings.GetInt('workspace.max_snapshots'));
  MCPMaxRequestBytes := Integer(AppSettings.GetInt('security.max_request_kib')) * 1024;
  Access.SetAutoApproval(AppSettings.GetBool('mcp.auto_approve'), AppSettings.GetBool('mcp.auto_approve_script'));
end;

end.
