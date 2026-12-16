import subprocess
out=subprocess.run(['build/probe'],capture_output=True,text=True,check=True).stdout
print(out)
checks={'closed pipe rejected':'rejected closed','selection limited to chosen line':'Extra fields included []','protected title excluded':'title in serialized payload: false','additional Claude text rejected':'Claude receipt accepted extra text: false','mismatched Codex receipt rejected':'rejected wrong','Codex refusal respected':'rejected decline','explicit text file included':'Full explicit file included'}
for label,marker in checks.items():print('PASS' if marker in out else 'REVIEW',label)
raise SystemExit(any(m not in out for m in checks.values()))
