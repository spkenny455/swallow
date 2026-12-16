#!/usr/bin/python3
import sys,json
def read():return json.loads(sys.stdin.readline())
assert read()['method']=='initialize'
print('{"id":1,"result":{}}',flush=True)
assert read()['method']=='initialized'
q=read()
assert q['method']=='thread/queue/add'
p=q['params']
assert p['threadId']=='11111111-2222-4333-8444-555555555555'
s=p['input'][0]['text']
assert 'PUBLIC_LINE' in s
assert len(p['input']) == (2 if s.startswith('ok-details') else 1)
if s.startswith('ok-details'):
    assert p['input'][1]['url'].startswith('data:image/png;base64,')
assert all((x in s)==s.startswith('ok-details') for x in ['WINDOW_MARKER','OTHER_LINES','QUERY_MARKER','DOCUMENT_MARKER'])
if s.startswith('closed'): sys.exit(0)
print(json.dumps({'id':2,'error':{}} if s.startswith('decline') else {'id':2,'result':{'queuedSubmission':{'clientUserMessageId':p['clientUserMessageId'] if s.startswith('ok') else 'wrong'}}}),flush=True)
