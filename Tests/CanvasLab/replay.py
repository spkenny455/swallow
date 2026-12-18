"""Replay in a fresh lab. This uses synthetic sheets only."""
import json, pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1]).resolve()
assert root.name.startswith("canvas-lab.") and not (root/"experiment.plist").exists()

def run(commands):
    proc = subprocess.run([root/"lab"],input=json.dumps(commands),text=True,capture_output=True,check=True)
    records = [json.loads(line) for line in proc.stdout.splitlines()]
    assert len(records)==len(commands)
    return records

cases = json.loads(pathlib.Path(__file__).with_name("cases.json").read_text())
results = run(cases)
errors = [r["error"] for r in results if "error" in r]
assert errors == ["Stale revision","overlap ax screen"],errors
for r in results:
    assert not r.get("warnings"),r
for before,after in [("first","undo1"),("drag1","redo1"),("long","undo2"),("moved","redo2")]:
    assert (root/(before+".png")).read_bytes()==(root/(after+".png")).read_bytes()
print("Undo, redo, archive reopen, native Shift-drag, stale edit and collision checks passed.")

def items(record):
    return {i["id"]:i for i in record["items"] if "id" in i}

initial=items(results[-1])
assert initial["settings"]["xywh"][:2]==[864,609]
assert initial["heading"]["xywh"][:2]==[302,-28]
assert initial["line"]["points"]==[[305,27],[379,23],[461,22],[500,25]]
assert len([i for i in results[-1]["items"] if "edge" in i])==9
assert initial["settings"]["text"]=="Open System Settings\nAllow access and try again"
print("Long label, nine edges and untouched notes/ink verified.")
# The label plus its padding must not cover an existing box. Check this
# independently of the tool's intersection report.
def occupied(x,y):
    for k,obj in initial.items():
        if k=="settings":continue
        u,v,w,h=obj["xywh"]
        dx,dy=(38,26) if obj["kind"]=="node" else (19,13)
        if x<u+w+dx and x+244+dx>u and y<v+h+dy and y+50+dy>v:
            return True
    return False

commands=[]
for y in [83,209,361,484,620,789]:
    for x in [-50,170,380,590,810,1030]:
        commands.extend([dict(op="move",id="settings",x=x,y=y),dict(op="read")])
records=run(commands)
counts=dict(accepted=0,overlap=0,unroutable=0)
previous=initial
for i in range(0,len(commands),2):
    target=commands[i]
    x,y=target["x"],target["y"]
    reply,read=records[i:i+2]
    current=items(read)
    assert not read["warnings"]
    if "error" in reply:
        assert current==previous
        if occupied(x,y): counts["overlap"]+=1
        else:
            counts["unroutable"]+=1
            print("Clear placement declined",x,y,reply["error"])
    else:
        assert not occupied(x,y)
        assert current["settings"]["xywh"][:2]==[x,y]
        assert all(obj==initial[k] for k,obj in current.items() if k!="settings")
        counts["accepted"]+=1
    previous=current
print("Placement grid",counts)
assert counts["accepted"] and counts["overlap"]
assert "error" not in run([dict(op="move",id="settings",x=864,y=609)])[0]
