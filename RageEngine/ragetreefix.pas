unit ragetreefix;

{ The FCL AVL trees (and LazUtils' TAvgLvlTree on top of them) take their nodes from one global
  manager that keeps a free list without any lock. Here the symbol loader thread fills its trees
  while the main thread and the scanners use others, so two trees can be handed the same node and
  the program crashes later inside a tree rotation or while a symbol list is cleared. The two
  methods of that manager are replaced by plain allocation. The object keeps its identity, because
  trees created earlier hold a reference to it: only its class changes, and the new class adds no
  fields. tests\treefix_test.pas shows the failure and the fix. }

{$mode objfpc}{$H+}

interface

implementation

uses
  AVL_Tree;

type
  TUnsharedNodeManager = class(TAVLTreeNodeMemManager)
  public
    procedure DisposeNode(ANode: TAVLTreeNode); override;
    function NewNode: TAVLTreeNode; override;
  end;

procedure TUnsharedNodeManager.DisposeNode(ANode: TAVLTreeNode);
begin
  ANode.Free;
end;

function TUnsharedNodeManager.NewNode: TAVLTreeNode;
begin
  Result := TAVLTreeNode.Create;
end;

initialization
  PPointer(NodeMemManager)^ := Pointer(TUnsharedNodeManager);

end.
