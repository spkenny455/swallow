"""Run against the lab's own disposable native Canvas window."""
import json, pathlib, subprocess, sys
root=pathlib.Path(sys.argv[1]).resolve()
assert root.name.startswith("canvas-lab.")
proc=subprocess.Popen([root/"lab","--live","--fixture"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
def call(op,error=None,**args):
    print(op,flush=True)
    print(json.dumps(dict(op=op,**args)),file=proc.stdin,flush=True)
    result=json.loads(proc.stdout.readline())
    assert result.get("error")==error,result
    return result

def render(name):
    call("render",name=name)
    return (root/(name+".png")).read_bytes()

def originals(r):
    return [i for i in r["items"] if i.get("kind") in ("ink","note") and len(i["id"])==36]

try:
    assert json.loads(proc.stdout.readline())["ready"]
    call("fixture")
    before=call("read")
    assert len(originals(before))==14,len(originals(before))
    image=render("sketch-only")
    ids=[i["id"] for i in originals(before) if i["text"]=="Select a region"]
    assert len(ids)==1
    proposal=dict(anchors=ids,nodes=[
        dict(id="select",text="Select region",color=1),
        dict(id="float",text="Float a copy\nKeep working",color=3),
        dict(id="cancel",text="Press Esc\nCancel",color=2),
        dict(id="back",text="Return to source")
    ],edges=[["select","float"],["select","cancel"],["float","back"],["cancel","back"]])
    call("personMoves")
    call("beside",error="Stale revision",revision=before["revision"],**proposal)
    moved=call("read")
    assert moved["revision"]!=before["revision"]
    busy=call("personEdits")
    call("read",error="Editing in progress")
    call("beside",error="Editing in progress",revision=busy["revision"],**proposal)
    call("finish")
    edited=call("read")
    assert any(i["text"]=="Quick capture  /  v2" for i in originals(edited))
    underlay=render("existing")
    assert underlay!=image
    call("beside",error="No clear space in view",anchors=ids,revision=edited["revision"],
         nodes=[dict(id="long",text="line\n"*50)])
    assert call("read")==edited
    call("beside",revision=edited["revision"],**proposal)
    combined=call("read")
    assert not combined["warnings"],combined["warnings"]
    assert originals(edited)==originals(combined)
    print("Agent placements",[(i["id"],i["xywh"]) for i in combined["items"] if i.get("kind")=="node"])
    final=render("combined")
    call("undo")
    assert call("read")==edited and render("undone")==underlay
    call("redo")
    assert render("redone")==final
    call("personDragsNode")
    shifted=call("read")
    assert shifted["revision"]!=combined["revision"] and originals(shifted)==originals(edited)
    assert "overlap float cancel" in shifted["warnings"],shifted["warnings"]
    def byid(record,identity):
        return next(x for x in record["items"] if x.get("id")==identity)
    assert byid(shifted,"float")["held"]
    call("tidy",revision=shifted["revision"])
    repaired=call("read")
    assert not repaired["warnings"],repaired["warnings"]
    assert byid(repaired,"float")==byid(shifted,"float")
    assert byid(repaired,"cancel")!=byid(shifted,"cancel")
    assert originals(edited)==originals(repaired)
    render("repaired")
    call("undo")
    assert call("read")==shifted
    assert render("dragged")!=final
    call("personDeletes")
    deleted=call("read")
    assert all("float" not in i.get("edge",[]) and i.get("id")!="float" for i in deleted["items"])
    assert originals(deleted)==originals(edited)
    call("undo")
    assert call("read")==shifted
    call("undo")
    assert render("restored")==final
finally:
    proc.stdin.close()
    assert proc.wait(timeout=10)==0
reopened=subprocess.run([root/"lab"],input='[{"op":"read"},{"op":"render","name":"reopened"}]',text=True,capture_output=True,check=True)
assert json.loads(reopened.stdout.splitlines()[0])==combined
assert (root/"reopened.png").read_bytes()==final
print("PASS: live mixed sheet, stale and busy edits, no space, preservation, drag, deletion, undo/redo and reopen.")
