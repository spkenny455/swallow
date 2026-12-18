"""Test a disposable archive produced by Tests/CanvasChecks.swift."""
import json, pathlib, plistlib, subprocess, sys, tempfile, shutil
lab=pathlib.Path(sys.argv[1]).resolve()
source=pathlib.Path(sys.argv[2]).resolve()
assert source.name.startswith("test-") and source.parent.name.startswith("swallow-")
before=plistlib.loads(source.read_bytes())
sheet=before["sheets"][0]
assert {o["kind"] for o in sheet["items"]}=={"note","ink","file","link","picture"}
assert len(before["sheets"])==2 and sheet.get("name") is None
with tempfile.TemporaryDirectory(prefix="canvas-lab.") as folder:
    root=pathlib.Path(folder)
    shutil.copy2(lab,root/"lab")
    target=root/"experiment.plist"
    target.write_bytes(source.read_bytes())
    def run(*cmds):
        r=subprocess.run([root/"lab"],input=json.dumps(cmds),capture_output=True,check=True,text=True)
        results=[json.loads(line) for line in r.stdout.splitlines()]
        for result in results: assert "error" not in result,result
        return results[-1]
    first=run(dict(op="open"),dict(op="read"))
    assert not first["warnings"]
    assert all(not obj["text"] for obj in first["items"] if obj["kind"]!="note")
    focus=next(o for o in first["items"] if o["kind"]=="picture")
    result=run(dict(op="open"),dict(op="beside",revision=first["revision"],anchors=[focus["id"]],
               nodes=[dict(id="read",text="Review notes"),dict(id="next",text="Follow up")],
               edges=[["read","next"]]),dict(op="reopen"),dict(op="read"))
    assert not result["warnings"]
    after=plistlib.loads(target.read_bytes())
    new=after["sheets"][0]
    assert len(new["items"])==len(sheet["items"])+5
    assert new["items"][:len(sheet["items"])]==sheet["items"]
    assert after["sheets"][1]==before["sheets"][1]
    assert new["scale"]==sheet["scale"] and new["origin"]==sheet["origin"]
    print("PASS: preserved",len(sheet["items"]),"existing objects, original viewport and other sheet at",new["scale"],"zoom")
