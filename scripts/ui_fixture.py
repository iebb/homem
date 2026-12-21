"""UI-test data served over HTTP, never bundled into the application."""
from datetime import datetime, timezone
from urllib.parse import parse_qs, urlparse
import threading
import uuid

LOCK = threading.RLock()
COLLECTIONS = {}
DOCUMENTS = {}
MESSAGES = {}
COUNTS = {}
SCENARIO = ''
COMPARISON_GATES = {}
MEMOH = None

# comparison-sample.md, including the escaped pipe and final newline.
COMPARISON = r"""## Which workspace fits?

**Studio** is the least expensive choice with enough memory. The free space below is for the project, after installing its tools.

| Workspace | Region | Memory | Free space | Estimated monthly cost | Notes |
| :--- | :---: | ---: | ---: | ---: | :--- |
| Local | 東京 | 4 GB | 8 GB | $0 | Keep for notes |
| **Studio** | Madrid | 16 GB | 120 GB | **$18** | Use `src` for A\|B tests |
| Archive | 台北 | 32 GB | 1,024 GB | $35 |  |

> The cost estimate excludes backups.

1. Open the **Studio** workspace.
2. Check the folder name before moving anything.

```text
| This is an example, not a second table. |
| --- |
| keep | these | bars |
```

### Next week’s time split

```spec
{"op":"add","path":"/root","value":"plan"}
{"op":"add","path":"/elements/plan","value":{"type":"Stack","props":{"gap":"md"},"children":["lead","hours"]}}
{"op":"add","path":"/elements/lead","value":{"type":"Text","props":{"text":"Keep the last hour free for review."},"children":[]}}
{"op":"add","path":"/elements/hours","value":{"type":"Table","props":{"title":"Hours by activity","columns":[{"key":"task","label":"Activity"},{"key":"mon","label":"Mon","align":"right"},{"key":"tue","label":"Tue","align":"right"}],"rows":[{"tue":2,"task":"Design","mon":3},{"task":"Build","mon":4,"tue":5},{"task":"Travel","mon":0,"tue":0}],"summary":{"task":"Total","mon":7,"tue":7},"footnote":"Hours exclude review time."},"children":[]}}
```

The schedule leaves time for feedback on both days.
"""


def comparison_chunks():
    # Hold each incomplete state until XCTest has observed it, independent of
    # simulator speed. Don't let an abandoned test resume on the next reset.
    with LOCK:
        gates = COMPARISON_GATES.copy()
    start = 0
    for stage, marker in [('separator', '| :--- | :---: | --'), ('spec', '"summary":{"task":"Total","mon":7,"tue":')]:
        end = COMPARISON.index(marker) + len(marker)
        yield COMPARISON[start:end]
        if not gates[stage].wait(timeout=30):
            raise ConnectionAbortedError('Comparison test stopped at ' + stage)
        start = end
    yield COMPARISON[start:]


def count(key):
    COUNTS[key] = COUNTS.get(key, 0) + 1
    return COUNTS[key]


def answer(turn_id, text):
    return dict(turn_id=turn_id, role='assistant', messages=[dict(id=1, type='text', content=text)])


class MemohReplay:
    """One synthetic Atlas workspace per reset. Only XCTest advances the stream."""
    def __init__(self, scenario):
        self.scenario = scenario
        self.listeners = set()
        self.pending_page = None
        self.fail_refresh = False
        self.chats = [
            dict(id=identifier, bot_id='atlas', type=kind, title=title, runtime_type=runtime,
                 updated_at=f'2026-12-{day}T12:00:00Z')
            for identifier, title, kind, runtime, day in [
                ('welcome', 'Kyoto · travel dates', 'chat', 'model', 18),
                ('budget', 'Kyoto · travel budget', 'chat', 'model', 17),
                ('studio', 'Studio · workspace comparison', 'chat', 'codex', 16),
                ('briefing', 'Morning briefing', 'schedule', 'model', 15),
                ('garden', 'Kyoto · garden shortlist', 'chat', 'model', 14),
            ]
        ]
        DOCUMENTS['/users/me'] = dict(id='ui-fixture-user', username='alex', display_name='Personal workspace', role='admin')
        MESSAGES['welcome'] = [
            dict(turn_id='travel', role='user', text='Which dates would give us a quieter weekend in Kyoto?', turn_position=1),
            dict(answer('travel', '## Kyoto in early spring\n\nI’d choose **March 5–7**. You’ll have two unhurried mornings before the busiest weeks of blossom season.\n\n**Friday** · Arrive before dinner and walk beside the river.\n\n**Saturday** · Visit a garden at opening time and pause for coffee in Higashiyama.\n\n**Sunday** · Leave the afternoon free for the train home.'), turn_position=2),
        ]
        MESSAGES['garden'] = [answer('garden', 'Start with the moss paths at Honen-in.')]
        if scenario in ('memoh-read', 'memoh-split'):
            # Keep a saved draft or split from changing another case's screenshots.
            DOCUMENTS['/users/me']['id'] = 'ui-fixture-' + scenario
        if scenario == 'memoh-split':
            MESSAGES['studio'] = [answer('options', COMPARISON)]
        if scenario == 'memoh-recover':
            # ids 101...150 are the latest 50 UI turns. The older page repeats 101.
            turns = []
            for index in range(26):
                offset = 99 + 2 * index
                question = f'What is the budget for day {index}?' if index else 'How should we plan the trip?'
                reply = f'Allow ¥{5000 + index * 100:,} for meals and travel.' if index else 'Start with the train fare.'
                if index == 25:
                    reply = 'Friday still fits the budget.'
                turns.append(dict(id=offset, turn_position=offset, turn_id=str(index), role='user', text=question))
                turns.append(dict(answer(str(index), reply), id=offset + 1, turn_position=offset + 1))
            MESSAGES['budget'] = turns
        if scenario == 'memoh-read':
            # Keep the comparison grid unchanged. Continue the *same* answer far
            # enough below it to require scrolling even in a large split view.
            self.text = COMPARISON.partition('### Next week')[0] + '''### Moving the project

**Monday** · Check that the design files open locally before making a copy. Keep the existing directory intact until review.

**Tuesday** · Copy source files first. Leave caches and generated files behind and rebuild them in Studio.

**Wednesday** · Run the comparison again with the full data set. Record the peak memory use and the duration of the longest step.

**Thursday** · Invite a teammate to check the build from a clean checkout. Keep the access list small while testing.

**Friday** · Export the final report and compare it with the original before switching the shared link.

Keep the original folder until review.'''
            MESSAGES['studio'] = [dict(turn_id='comparison', role='user', text='Compare the workspaces and plan the move.', turn_position=1)]

    def chats_page(self, query):
        cursor = query.get('cursor', ['first'])[0]
        attempt = count('chats:' + cursor)
        if set(query) - {'cursor', 'limit', 'types'} or query.get('limit') != ['50']:
            return {'message': 'Unexpected list query'}, 400
        if self.scenario == 'memoh-chats' and attempt == 1:
            return {'message': 'List unavailable'}, 503
        if cursor == 'first':
            return {'items': self.chats[:-1], 'next_cursor': 'kyoto-older'}, 200
        if cursor == 'kyoto-older':
            return {'items': self.chats[-2:]}, 200
        return {'message': 'Unexpected cursor'}, 400

    def history_page(self, query):
        boundary = query.get('before_message_id', ['latest'])[0]
        attempt = count('history:' + boundary)
        if query.get('limit') != ['50'] or boundary not in ('latest', '101'):
            return {'message': 'Unexpected history boundary'}, 400
        if attempt == 1 or self.fail_refresh:
            self.fail_refresh = False
            return {'message': 'History unavailable'}, 503
        turns = MESSAGES['budget']
        return {'items': turns[-50:] if boundary == 'latest' else turns[:3]}, 200

    def subscribe(self, session, send):
        if self.scenario == 'memoh-recover' and session == 'budget':
            # An idle runtime snapshot asks ChatModel for a background refresh.
            # Deliver it only after both explicit retries have been observed.
            with LOCK:
                self.listeners.add(send)
            return True
        if session != 'studio':
            return False
        if self.scenario == 'memoh-read':
            with LOCK:
                self.listeners.add(send)
            run = dict(answer('comparison', self.text), run_id='move', status='running')
        else:
            approval = dict(approval_id='archive', status='pending', can_approve=True)
            run = dict(run_id='prepare', turn_id='archive', status='waiting_decision', messages=[
                dict(id=1, type='text', content='May I save the comparison in Studio?'),
                dict(id=2, type='tool', name='write_file', approval=approval),
            ])
        send(dict(type='runtime_snapshot', session_id=session, epoch='studio', seq=1,
                  snapshot=dict(epoch='studio', seq=1, current_run_view=run)))
        return True

    def advance(self, stage):
        with LOCK:
            if self is not MEMOH:
                return {}, 409
            if stage == 'release' and self.pending_page is not None:
                self.pending_page.set()
                return {}, 200
            if self.scenario == 'memoh-recover' and stage == 'refresh':
                self.fail_refresh = True
                event = dict(type='runtime_snapshot', session_id='budget',
                             snapshot=dict(epoch='budget', seq=1, current_run_view=None))
            elif self.scenario == 'memoh-read' and stage in ('append', 'finish', 'reply', 'grow'):
                event = self.read_delta(stage)
            else:
                return {}, 404
            listeners = list(self.listeners)
        # Both the list and open chat can be subscribed. Never hold LOCK for
        # socket I/O: completing a turn immediately causes a real history GET.
        delivered = False
        for send in listeners:
            try:
                send(event)
                delivered = True
            except (ConnectionError, ValueError):
                pass  # A compact list may have closed its socket.
        return {}, 200 if delivered else 409

    def read_delta(self, stage):
        if stage == 'append':
            chunk = '\n\nCheck the copied files before removing anything.\n\nReserve an hour for review.'
            self.text += chunk
            seq, delta = 2, dict(message_appends=[dict(id=1, type='text', content=chunk)])
        elif stage == 'finish':
            MESSAGES['studio'].append(dict(answer('comparison', self.text), turn_position=2))
            seq, delta = 3, dict(run=dict(run_id='move', status='completed'))
        elif stage == 'reply':
            run = dict(answer('handoff', 'Your handoff plan is ready.'), run_id='review', status='running')
            seq, delta = 4, dict(current_run_view=run)
        elif stage == 'grow':
            chunk = '''

## Review checklist

1. Confirm all source files were copied.
2. Check that paths in the build point to Studio.
3. Open the report on a second device.
4. Ask the reviewer to check the preview.
5. Record the last backup date.
6. Switch the team link after approval.

Keep the backup for one week.'''
            seq, delta = 5, dict(message_appends=[dict(id=1, type='text', content=chunk)])
        return dict(type='runtime_delta', session_id='studio', epoch='studio', seq=seq, delta=delta)


def reset(scenario=""):
    global SCENARIO, MEMOH
    with LOCK:
        if MEMOH and MEMOH.pending_page:
            MEMOH.pending_page.set()
        SCENARIO = scenario
        COMPARISON_GATES.clear()
        COLLECTIONS.clear(); DOCUMENTS.clear(); MESSAGES.clear(); COUNTS.clear()
        COLLECTIONS['/bots'] = [dict(id=b, name=b, display_name=n, is_active=True, status='ready', current_user_permissions=['chat','manage']) for b,n in [('atlas','Atlas'),('mika','Mika'),('sage','Sage')]]
        for b in ['atlas','mika','sage']:
            base='/bots/'+b
            COLLECTIONS[base+'/sessions'] = []
            COLLECTIONS[base+'/memory'] = [{'id':'memory-1','memory':'Prefers thoughtful answers with concrete examples.'}]
            COLLECTIONS[base+'/schedule'] = [{'id':'morning','name':'Morning perspective','command':'Fixture task','pattern':'0 9 * * *','enabled':True}]
            COLLECTIONS[base+'/agents'] = [{'id':'native','name':'Memoh','type':'native','enabled':True}]
            DOCUMENTS[base+'/workspace-targets'] = {'targets':[{'target_id':'native','kind':'native','primary':True},{'target_id':'fixture-mac','kind':'remote','name':'Studio Mac','online':True,'status':'online'}]}
            DOCUMENTS[base+'/settings'] = {'language':'en'}
            DOCUMENTS[base+'/container'] = {'status':'running','runtime':'docker','id':'workspace-'+b}
            if scenario == 'resource-metrics':
                DOCUMENTS[base+'/container/metrics'] = {
                    'metrics': {'cpu': {'usage_nanocores': 500_000_000}, 'memory': {'usage_bytes': 268_435_456, 'limit_bytes': 1_073_741_824}, 'storage': {'used_bytes': 536_870_912}},
                    'resource_limits': {'applied': {'cpu_millicores': 2000, 'memory_bytes': 1_073_741_824, 'storage_bytes': 10_737_418_240}},
                }
            DOCUMENTS[base+'/token-usage'] = {'chat':[],'discuss':[],'schedule':[],'acp_agent':[]}
            DOCUMENTS[base+'/checks'] = {'state':'ok','issues':[]}
        COLLECTIONS['/bots/atlas/sessions'] = [dict(id=i,bot_id='atlas',title=t,type='chat',updated_at='2026-09-16T14:00:00Z') for i,t in [('welcome','A place for your next idea'),('research','A weekend in Kyoto')]]
        MESSAGES['welcome'] = [{'turn_id':'welcome','role':'assistant','messages':[{'id':1,'type':'text','content':'A conversation from the local test server.'}],'timestamp':'2026-09-16T14:00:00Z'}]
        if scenario == 'comparison':
            COLLECTIONS['/bots/atlas/sessions'] = [dict(id='comparison', bot_id='atlas', title='Workspaces', type='chat', updated_at='2026-09-17T00:00:00Z')]
            COMPARISON_GATES.update(separator=threading.Event(), spec=threading.Event())
        if scenario == 'screenshots':
            COLLECTIONS['/bots/atlas/sessions'] = [
                dict(id=i,bot_id='atlas',title=t,type='chat',updated_at='2026-09-30T14:00:00Z')
                for i,t in [
                    ('welcome','A calmer way to plan the week'),
                    ('research','A weekend in Kyoto'),
                    ('writing','Shape a new product story'),
                ]
            ]
            MESSAGES['welcome'] = [
                {'turn_id':'plan-user','role':'user','text':'Help me make room for focused work, a team check-in, and a little time outdoors this week.','timestamp':'2026-09-30T13:58:00Z'},
                {'turn_id':'plan-answer','role':'assistant','messages':[{'id':1,'type':'text','content':'Here is a rhythm that leaves room to breathe:\n\n**Monday–Tuesday** · Protect two morning focus blocks for the work that needs your full attention.\n\n**Wednesday** · Hold the team check-in after lunch, when everyone has progress to share.\n\n**Thursday–Friday** · Keep one open afternoon for follow-ups, then step outside before the day ends.\n\nI can turn this into a checklist or help you adjust it around your calendar.'}],'timestamp':'2026-09-30T14:00:00Z'},
            ]
            MESSAGES['research'] = [
                {'turn_id':'kyoto-user','role':'user','text':'Plan a slow weekend in Kyoto with gardens, good coffee, and time to wander.','timestamp':'2026-09-30T12:00:00Z'},
                {'turn_id':'kyoto-answer','role':'assistant','messages':[{'id':1,'type':'text','content':'**Saturday** · Begin early on the Philosopher’s Path, pause for coffee in Higashiyama, and leave the afternoon open for small streets and galleries.\n\n**Sunday** · Visit a garden in the morning, linger over lunch, and save the last hour for a quiet walk by the Kamo River.\n\nThe plan is intentionally light, so each discovery has room to become the next stop.'}],'timestamp':'2026-09-30T12:02:00Z'},
            ]
            MESSAGES['writing'] = [
                {'turn_id':'story-user','role':'user','text':'Give our new workspace a simple, human introduction.','timestamp':'2026-09-30T10:00:00Z'},
                {'turn_id':'story-answer','role':'assistant','messages':[{'id':1,'type':'text','content':'**A place for your next idea.**\n\nBring your conversations, files, and tools together in one calm workspace. Move between tasks without losing the thread, and let your assistant help you make progress at your own pace.'}],'timestamp':'2026-09-30T10:01:00Z'},
            ]
            DOCUMENTS['/users/me'] = {'id':'ui-fixture-user','username':'alex','display_name':'Alex Morgan','role':'admin'}
        if scenario == 'tools':
            MESSAGES['welcome'] = [{'turn_id':'tools','role':'assistant','messages':[{'id':1,'type':'tool','name':'read_file','input':{'path':'/data/notes.txt'},'output':'Read notes.'},{'id':2,'type':'tool','name':'web_search','input':{'query':'weather'},'output':'Found results.'},{'id':3,'type':'tool','name':'update_schedule','input':{'name':'Morning'},'output':'Schedule updated.'},{'id':4,'type':'text','content':'Your schedule is up to date.'}]}]
        COLLECTIONS['/models'] = []
        COLLECTIONS['/providers'] = [{'id':'fixture-provider','name':'Example provider','client_type':'openai-responses'}]
        if scenario != 'screenshots':
            DOCUMENTS['/users/me'] = {'id':'ui-fixture-user','username':'fixture','display_name':'Fixture User','role':'admin'}
        MEMOH = MemohReplay(scenario) if scenario.startswith('memoh') else None


def account_key(authorization):
    return 'second' if authorization == 'Bearer homem-local-fixture-second-token' else 'first'


def message_key(account, session):
    return ('second|' if account == 'second' else '') + session


def response(path, method, body=None, authorization=''):
    parsed=urlparse(path); path=parsed.path; query=parse_qs(parsed.query); body=body or {}
    account=account_key(authorization)
    replay = MEMOH
    if replay and method == 'POST' and path.startswith('/ui/memoh/'):
        return replay.advance(path.rsplit('/', 1)[1])
    if (replay and replay.scenario == 'memoh-switch' and account == 'first' and method == 'GET'
            and path == '/ui-api/bots/atlas/sessions' and query.get('cursor') == ['kyoto-older']):
        with LOCK:
            gate = replay.pending_page = threading.Event()
            count('page:waiting')
        # Allow the switch, next list and test-control requests on other threads.
        if not gate.wait(timeout=40):
            return {}, 504
        with LOCK:
            if MEMOH is not replay:
                return {}, 409
    with LOCK:
        if path=='/ui/reset': reset(body.get('scenario','')); return {},200
        if path=='/ui/counts': return dict(COUNTS),200
        if method == 'POST' and path.startswith('/ui/comparison/'):
            gate = COMPARISON_GATES.get(path.rsplit('/', 1)[1])
            if gate is None: return {},404
            gate.set()
            return {},200
        COUNTS[path]=COUNTS.get(path,0)+1
        COUNTS[method+' '+path]=COUNTS.get(method+' '+path,0)+1
        if path=='/api/v1/auth/email-code/send': return {'resend_after':60},200
        if path=='/api/v1/auth/email-code/verify':
            if body.get('code') != '123456': return {'message':'Invalid code'},400
            return {'mfa_required':True,'mfa_token':'fixture-mfa'},200
        if path=='/api/v1/auth/verify-mfa':
            if body.get('totp_code') != '654321': return {'message':'Invalid code'},400
            return {},200
        if path=='/api/v1/users/me': return {'user':{'id':'fixture-official','email':'person@example.com'}},200
        if path=='/api/v1/teams': return {'teams':[{'team':{'team_id':'one','name':'Personal workspace'}},{'team':{'team_id':'two','name':'Team workspace'}}]},200
        path=path.removeprefix('/ui-api')
        if path=='/auth/login':
            token='homem-local-fixture-second-token' if body.get('username')=='fixture-two' else 'homem-local-fixture-token'
            return {'access_token':token},200
        if account=='second' and path=='/users/me':
            return {'id':'ui-fixture-second','username':'fixture-two','display_name':'Second Fixture User','role':'admin'},200
        if account=='second' and path=='/bots/atlas/sessions':
            return {'items':[dict(id='welcome',bot_id='atlas',title='Second account conversation',type='chat',updated_at='2026-09-16T14:00:00Z')]},200
        if MEMOH and account == 'first':
            if method != 'GET' and path.startswith('/bots/'):
                count('chat:mutations')
            if method == 'GET' and path == '/bots/atlas/sessions':
                return MEMOH.chats_page(query)
            if (SCENARIO == 'memoh-recover' and path == '/bots/atlas/messages'
                    and query.get('session_id') == ['budget']):
                return MEMOH.history_page(query)
        if path.endswith('/messages'):
            return {'items':MESSAGES.get(message_key(account,query.get('session_id',[''])[0]),[])},200
        if path.endswith('/queue'): return {'steer':[],'follow_up':[],'steer_supported':True},200
        if path.endswith('/container/fs/list'):
            if account=='second': return {'entries':[{'name':'SECOND.md','path':'/data/SECOND.md','isDir':False,'size':100}]},200
            if SCENARIO == 'memoh-split':
                return {'entries':[{'name':'Studio notes.md','path':'/data/Studio notes.md','isDir':False,'size':840}]},200
            if SCENARIO == 'screenshots':
                return {'entries':[
                    {'name':'Weekly plan.md','path':'/data/Weekly plan.md','isDir':False,'size':1840},
                    {'name':'Kyoto ideas.md','path':'/data/Kyoto ideas.md','isDir':False,'size':2560},
                    {'name':'Product story.md','path':'/data/Product story.md','isDir':False,'size':980},
                    {'name':'Research notes.md','path':'/data/Research notes.md','isDir':False,'size':3120},
                    {'name':'Launch checklist.md','path':'/data/Launch checklist.md','isDir':False,'size':1450},
                    {'name':'Reading list.md','path':'/data/Reading list.md','isDir':False,'size':760},
                ]},200
            return {'entries':[{'name':'AGENTS.md','path':'/data/AGENTS.md','isDir':False,'size':100}]},200
        if path.endswith('/container/fs/read'):
            content='# A workspace of your own\n\nThis file comes from the local test fixture.\n'
            if SCENARIO == 'screenshots':
                content='# Weekly plan\n\n## Make room for what matters\n\n- [ ] Protect two morning focus blocks\n- [ ] Prepare Wednesday’s team check-in\n- [ ] Keep Friday afternoon open for follow-ups\n- [ ] Step outside before the day ends\n\nA little breathing room makes the week work better.\n'
            return {'content':content,'revision':'fixture'},200
        if method in ('PUT','PATCH'):
            if path in DOCUMENTS:
                DOCUMENTS[path].update(body)
                return DOCUMENTS[path],200
            parent,_,identifier=path.rpartition('/')
            record=next((x for x in COLLECTIONS.get(parent,[]) if x.get('id')==identifier),None)
            if record is not None:
                record.update(body)
                return record,200
            return {'message':'Fixture item not found'},404
        if '/sessions/' in path: return {'id':path.rsplit('/',1)[1],'type':'chat','settings':{}},200
        if method=='GET':
            if path in COLLECTIONS: return {'items':COLLECTIONS[path]},200
            if path in DOCUMENTS: return DOCUMENTS[path],200
            parent,_,identifier=path.rpartition('/')
            value=next((x for x in COLLECTIONS.get(parent,[]) if x.get('id')==identifier),None)
            if value: return value,200
            return {'items':[]},200
        if method=='POST' and path in COLLECTIONS:
            value={**body,'id':str(uuid.uuid4()),'updated_at':datetime.now(timezone.utc).isoformat()}
            if path.endswith('/memory'): value['memory']=body.get('message','')
            if path.endswith('/sessions'): value['bot_id']=path.split('/')[2]
            COLLECTIONS[path].append(value)
            return value,200
        parent,_,identifier=path.rpartition('/')
        if method=='DELETE':
            COLLECTIONS[parent]=[x for x in COLLECTIONS.get(parent,[]) if x.get('id')!=identifier]
            return {},200
        return body,200

reset()
