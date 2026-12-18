"""Drive the real status-menu action and installed CLI links inside a throwaway home."""
import sys,json,pathlib,subprocess,os,signal
home=pathlib.Path(sys.argv[1])
assert home.parent==pathlib.Path("/private/tmp") and home.name.startswith("swallow-access.")
binary=home/"Swallow.app/Contents/MacOS/Siderail"
cli=home/".local/bin/swallow"
skill=home/"Swallow.app/Contents/Resources/swallow/SKILL.md"
links=[home/x/"skills/swallow" for x in (".agents",".claude")]
p=subprocess.Popen([binary,"--verify-access-menu"],env=dict(os.environ,SWALLOW_TEST_HOME=str(home)),stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
def choose(button,level):
    print(button,file=p.stdin,flush=True)
    actual=p.stdout.readline().strip()
    assert actual==level,(button,actual)
def call(*args,patch=None,error=None,direct=False):
    a=subprocess.run([binary if direct else cli,"canvas",*args],input=json.dumps(patch).encode() if patch else None,
                     capture_output=True,timeout=12)
    if error:
        assert a.returncode!=0 and error in a.stderr.decode(),(args,a.stderr,a.stdout[:100])
        return
    assert a.returncode==0,(args,a.stderr)
    if args[0]=="view":
        assert a.stdout.startswith(b"\x89PNG")
        (home/"sheet.png").write_bytes(a.stdout)
        return a.stdout
    return json.loads(a.stdout)
def timeout(*_):raise TimeoutError("Access test timed out")
signal.signal(signal.SIGALRM,timeout)
signal.alarm(50)
try:
    assert p.stdout.readline().strip()=="ready"
    call("list",error="Access is off",direct=True)
    choose("Cancel","Off")
    assert not cli.exists()
    choose("Enable and Copy","Read and Write")
    for link in links:
        assert link.is_symlink() and (link/"SKILL.md").samefile(skill)
    assert cli.is_symlink()
    assert len(call("list")["sheets"])==1
    assert len(call("read")["items"])==2
    assert [i["text"] for i in call("selection")["items"]]==["Original idea"]
    prompt=(home/"prompt.txt").read_text()
    assert "~/.agents/skills/swallow/SKILL.md" in prompt
    assert "~/.local/bin/swallow canvas list" in prompt and "only list" in prompt
    assert subprocess.run([cli,"canvas","--help"],capture_output=True,check=True).stdout.startswith(b"swallow canvas list")
    # Resolve the literal paths from a fresh shell without relying on PATH or aliases.
    import re
    assert "sandbox" in prompt and "permission for the list command alone" in prompt
    checks=re.findall(r"~/.local/bin/swallow canvas (?:--help|list)\b",prompt)
    assert checks==["~/.local/bin/swallow canvas --help","~/.local/bin/swallow canvas list"]
    def clean_shell(command):
        return subprocess.run(["/bin/zsh","-f","-c",command],env={"HOME":str(home),"PATH":"/usr/bin:/bin"},
                              capture_output=True,check=True,timeout=12).stdout
    assert clean_shell("cat ~/.agents/skills/swallow/SKILL.md")==skill.read_bytes()
    assert clean_shell(checks[0]).startswith(b"swallow canvas list")
    assert json.loads(clean_shell(checks[1]))=={"sheets":[{"name":"Sheet 1","number":1}]}
    print("PASS fresh shell, setup skill path, help and exact sheet list")
    choose("sidebar","Copied")
    choose("Copy Setup Prompt","Read and Write")
    assert (home/"prompt.txt").read_text()==prompt
    print("PASS sidebar, cancel leaves clipboard intact, enable and copy, repeat copy, skill and CLI links")
    created=call("create","Proposal")
    assert created["number"]==2
    sheet=call("read","Proposal")
    assert not sheet["items"]
    patch={"revision":sheet["revision"],"nodes":[{"id":"draft","text":"Draft"},{"id":"review","text":"Review","color":1}],"edges":[["draft","review"]]}
    applied=call("apply","2","--file","-",patch=patch)
    assert applied["revision"]!=sheet["revision"]
    call("apply","2","--file","-",patch=patch,error="Stale revision")
    read=call("read","2")
    assert len(read["items"])==3 and read["items"][2]["edge"]==["draft","review"]
    before=call("view","2")
    x,y=read["items"][1]["frame"][:2]
    moved=call("apply","2","--file","-",patch={"revision":read["revision"],"moves":[{"id":"review","x":x+135,"y":y}],"edits":{"draft":"First draft"}})
    assert before!=call("view","2")
    call("undo","2",applied["revision"],error="No matching")
    undone=call("undo","2",moved["revision"])
    assert before==call("view","2")
    assert len(call("read","Sheet 1")["items"])==2
    assert call("selection")["items"][0]["text"]=="Original idea"
    # Reuse the bundled skill example and add a real note and native ink.
    example=json.loads(skill.read_text().split("```json\n")[1].split("\n```")[0])
    assert example["nodes"]==patch["nodes"] and example["edges"]==patch["edges"]
    target=call("create","Field study")
    manual={"revision":target["revision"],"nodes":[
        {"id":"title","kind":"note","text":"Flight","size":34,"x":90,"y":110},
        {"id":"stroke","points":[[96,183],[148,159],[196,180]],"color":1},
        {"id":"text","kind":"note","text":"Wing shape","x":90,"y":213,"styles":[
             {"start":0,"length":4,"size":21,"bold":True,"italic":True,"underline":True}]}]}
    f=home/"patch.json"
    f.write_text(json.dumps(manual))
    call("apply","3","--file",str(f))
    drawing=call("read","3")
    assert drawing["items"][0]["styles"][0]["size"]==34
    assert drawing["items"][1]["points"]==manual["nodes"][1]["points"]
    assert drawing["items"][2]["styles"][0]["underline"]
    call("apply","3","--file","-",patch={"revision":drawing["revision"],"moves":[{"id":"text","x":90,"y":110}]},error="Overlap")
    assert drawing==call("read","3")
    call("apply","3","--file","-",patch={"revision":drawing["revision"],"nodes":[{"id":"start","text":"Plan"},{"id":"finish","text":"Fly"}],"anchors":["text"],"edges":[["start","finish"]]})
    assert call("read","3")["items"][:3]==drawing["items"]
    call("view","3")
    print("PASS bundled skill example, formatted text, ink, file input, collision guard and anchored placement")
    print("PASS create, apply, stale edits, moving, rewriting, render, undo and unchanged original sheet",flush=True)
    assert len(call("list")["sheets"])==3
    choose("Turn Off Access","Off")
    assert all(not x.is_symlink() for x in [cli,*links])
    call("list",error="Access is off",direct=True)
    print("PASS immediate revocation",flush=True)
finally:
    if p.poll() is None:
        print("quit",file=p.stdin,flush=True)
        try:p.wait(timeout=2)
        except subprocess.TimeoutExpired:p.terminate()
