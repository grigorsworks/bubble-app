#!/usr/bin/env python3
"""Stands in for the `claude` command and fails in the way named in FAKE. State between starts is kept in FAKE_DIR."""
import sys, os, json, time, uuid
how, place = os.environ['FAKE'], os.environ['FAKE_DIR']
count = os.path.join(place, 'starts'); n = int(open(count).read()) + 1 if os.path.exists(count) else 1; open(count, 'w').write(str(n))
def out(x): sys.stdout.write((x if isinstance(x, str) else json.dumps(x)) + '\n'); sys.stdout.flush()
def ev(e): out({'type': 'stream_event', 'event': e})
def text(t):
    ev({'type': 'message_start', 'message': {'usage': {'input_tokens': 10}}})
    ev({'type': 'content_block_delta', 'delta': {'type': 'text_delta', 'text': t}})
    ev({'type': 'message_stop'}); out({'type': 'result', 'subtype': 'success', 'is_error': False, 'result': t})
def bad(kind, words, status=None):
    out({'type': 'assistant', 'error': kind, 'message': {'model': '<synthetic>', 'content': [{'type': 'text', 'text': words}]}})
    out({'type': 'result', 'subtype': 'success', 'is_error': True, 'result': words, 'api_error_status': status})
def call(name, args):
    i = 'toolu_' + uuid.uuid4().hex[:8]
    ev({'type': 'message_start', 'message': {'usage': {}}})
    out({'type': 'assistant', 'parent_tool_use_id': None, 'message': {'model': 'm', 'content': [{'type': 'tool_use', 'id': i, 'name': 'mcp__bubble__' + name, 'input': args}]}})
    ev({'type': 'message_stop'})
    out({'type': 'control_request', 'request_id': i, 'request': {'subtype': 'mcp_message', 'message': {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': name, '_meta': {'claudecode/toolUseId': i}}}}})
owed = []
def pair():
    # A step and the closing words in one turn, as Claude does it.
    use = [('toolu_' + uuid.uuid4().hex[:8], 'mac', {'do': 'volume', 'value': '20'}), ('toolu_' + uuid.uuid4().hex[:8], 'done', {'say': 'Volume is at 20.'})]
    ev({'type': 'message_start', 'message': {'usage': {}}})
    out({'type': 'assistant', 'parent_tool_use_id': None, 'message': {'model': 'm', 'content': [{'type': 'tool_use', 'id': i, 'name': 'mcp__bubble__' + n, 'input': a} for i, n, a in use]}})
    ev({'type': 'message_stop'}); owed[:] = [i for i, _, _ in use]
    for i, n, a in use: out({'type': 'control_request', 'request_id': i, 'request': {'subtype': 'mcp_message', 'message': {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': n, '_meta': {'claudecode/toolUseId': i}}}}})
if how == 'dies-at-start' or (how == 'dies-once' and n == 1): sys.exit(1)
if how == 'old-version': sys.stderr.write("error: unknown option '--thinking'\n"); sys.exit(1)
if how == 'deaf-at-start' and n == 1: time.sleep(600)
import random
if how == 'chaos':
    random.seed(os.getpid())
    if random.random() < .05: sys.exit(3)
said = 0
for line in sys.stdin:
    m = json.loads(line)
    if m['type'] == 'control_request':
        if m['request']['subtype'] == 'interrupt' and how != 'wont-stop': out({'type': 'result', 'subtype': 'error', 'is_error': True})
        continue
    if m['type'] == 'control_response':
        i = m.get('response', {}).get('request_id')
        if i in owed:
            if how == 'closes-dies': os._exit(9)
            if how == 'closes-silent': time.sleep(600)
            if how == 'chaos' and random.random() < .08: time.sleep(600)
            owed.remove(i); out({'type': 'user', 'message': {'role': 'user', 'content': [{'type': 'tool_result', 'tool_use_id': i, 'content': 'ok'}]}})
            continue
        if how == 'chaos':
            x = random.random()
            if x < .05: os._exit(9)
            if x < .08: time.sleep(600)
            if x < .4: call('mac', {'do': 'volume', 'value': str(random.randint(0, 99))}); continue
            text('Finished.'); continue
        if how == 'dies-after-step' and n == 1: os._exit(9)
        if how == 'freezes-after-step' and n == 1: time.sleep(600)
        if how == 'net-after-step' and n <= 3: bad('server_error', 'API Error: Connection dropped (ECONNRESET)'); continue
        text('Volume is set.'); continue
    said += 1
    words = m['message']['content']
    open(os.path.join(place, 'heard'), 'a').write(json.dumps([n, words]) + '\n')
    if how == 'chaos':
        x = random.random()
        if x < .05: os._exit(9)
        if x < .08: time.sleep(600)
        if x < .13: bad('server_error', 'ECONNRESET'); continue
        time.sleep(random.random() * .15)
        if x < .35: pair(); continue
        if x < .6: call('mac', {'do': 'volume', 'value': str(random.randint(0, 99))}); continue
        text('Hello there.'); continue
    if how.startswith('closes') and n == 1 and said == 1: pair()
    elif how in ('dies-after-step', 'freezes-after-step', 'net-after-step') and n == 1: call('mac', {'do': 'volume', 'value': '20'})
    elif how == 'net-after-step' and n <= 3: bad('server_error', 'API Error: Connection dropped (ECONNRESET)')
    elif how == 'freeze-once' and n == 1: time.sleep(600)
    elif how == 'freeze-always': time.sleep(600)
    elif how == 'half-word' and n == 1: ev({'type': 'message_start', 'message': {}}); ev({'type': 'content_block_delta', 'delta': {'type': 'text_delta', 'text': 'Hal'}}); time.sleep(600)
    elif how == 'dies-mid-word' and n == 1: ev({'type': 'content_block_delta', 'delta': {'type': 'text_delta', 'text': 'Hal'}}); os._exit(9)
    elif how == 'offline': bad('server_error', 'API Error: Connection error. (ENOTFOUND)')
    elif how == 'signed-out': bad('authentication_failed', 'Not logged in. Please run /login', 401)
    elif how == 'limit':
        out({'type': 'rate_limit_event', 'rate_limit_info': {'status': 'rejected', 'resetsAt': int(time.time()) + 3600}}); bad('rate_limit', "You've hit your limit", 429)
    elif how == 'busy-once' and n == 1: bad('overloaded', 'Overloaded', 529)
    elif how == 'garbage': out('not json at all {{{'); out('[]'); out('"x"'); out({'type': 'new_thing_2027', 'x': 1}); out({'type': 'assistant', 'message': 5}); out('x' * 3_000_000); text('Fine.')
    elif how == 'too-long' and n == 1: bad('invalid_request', 'Prompt is too long', 400)
    elif how == 'thinks-long': 
        for _ in range(8): time.sleep(.4); ev({'type': 'content_block_delta', 'delta': {'type': 'thinking_delta', 'thinking': 'x'}})
        text('Thought about it.')
    elif how == 'tidies' and said == 1: out({'type': 'system', 'subtype': 'status', 'status': 'compacting'}); time.sleep(3); text('Tidied up.')
    elif how == 'wont-stop' and n == 1: time.sleep(600)
    else: text('Hello there.')
