library fake_mono;
{ Stand-in for a Mono runtime, for the live tests of the Mono data collector: it exports the few
  functions the collector needs to find a runtime, attach to it and list one domain holding one
  assembly. The collector takes any module that exports mono_thread_attach for the runtime. This
  exercises the DLL, its pipe and monoscript.lua, not Mono itself. }
{$mode objfpc}{$H+}

type
  TMonoFunc = procedure(Item, User: Pointer); cdecl;

var
  Domain, Assembly_, Image: LongInt;

function thread_attach(ADomain: Pointer): Pointer; cdecl;
begin
  Result := @Domain;
end;

procedure thread_detach(AThread: Pointer); cdecl;
begin
end;

function get_root_domain: Pointer; cdecl;
begin
  Result := @Domain;
end;

function domain_get: Pointer; cdecl;
begin
  Result := @Domain;
end;

function domain_set(ADomain: Pointer; Force: LongInt): LongInt; cdecl;
begin
  Result := 1;
end;

procedure domain_foreach(Func: TMonoFunc; User: Pointer); cdecl;
begin
  Func(@Domain, User);
end;

procedure assembly_foreach(Func: TMonoFunc; User: Pointer); cdecl;
begin
  Func(@Assembly_, User);
end;

function assembly_get_image(AAssembly: Pointer): Pointer; cdecl;
begin
  if AAssembly = @Assembly_ then Result := @Image else Result := nil;
end;

function image_get_name(AImage: Pointer): PAnsiChar; cdecl;
begin
  Result := 'RageStandInAssembly';
end;

function image_get_filename(AImage: Pointer): PAnsiChar; cdecl;
begin
  Result := 'C:\stand-in\RageStandInAssembly.dll';
end;

exports
  thread_attach name 'mono_thread_attach',
  thread_detach name 'mono_thread_detach',
  get_root_domain name 'mono_get_root_domain',
  domain_get name 'mono_domain_get',
  domain_set name 'mono_domain_set',
  domain_foreach name 'mono_domain_foreach',
  assembly_foreach name 'mono_assembly_foreach',
  assembly_get_image name 'mono_assembly_get_image',
  image_get_name name 'mono_image_get_name',
  image_get_filename name 'mono_image_get_filename';

begin
end.
