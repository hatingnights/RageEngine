"""Live checks of the access model and of every tool group against the real exe and a test process.
The script plays both sides: the AI client over HTTP, and the person, by pressing buttons in the
windows of the RageEngine process it was given.
Usage: python -I runtime_mcp_flows.py <mcp-session.json> <rageengine pid> <rage_target.exe> <work dir> [closing|auto|x86]
The server must be running with no grant; RAGEENGINE_TABLES_DIR of the app must be <work dir>\\tables.
"x86" says that rage_target.exe is the 32 bit build: the same checks, for a 32 bit process.
With "closing" only the last scenario runs: RageEngine is closed while the client holds a grant.
With "auto" only the opt-in auto-approval runs; the app must start with default settings."""
import ctypes
import os
import shutil
import subprocess
import sys
import time
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mcp_live  # noqa: E402
from mcp_live import (Server, check, child, children, click, close, enabled, find_window, finish,  # noqa: E402
                      invoke_menu, main_window, menu_item, read_json, send, text_of, top_windows,
                      user32, wait_until, class_of, click_status, key, send, width_of, accented, save_picture,
                      activate, active_window,
                      press_button, tick_box, pointer_over)

server = Server(sys.argv[1])
APP = int(sys.argv[2])
TARGET_EXE = sys.argv[3]
WORK = sys.argv[4]
ASK = 'RageEngine | AI access request'
GRANT = 'RageEngine | Allow AI access'
MAIN = main_window(APP)
targets = []
BITS = 32 if 'x86' in sys.argv[5:] else 64
if BITS == 32:
    mcp_live.PREFIX = '32 bit: '


class Target:
    def __init__(self, name):
        self.folder = os.path.join(WORK, name)
        shutil.rmtree(self.folder, ignore_errors=True)
        os.makedirs(self.folder)
        self.process = subprocess.Popen([TARGET_EXE, self.folder])
        targets.append(self)
        self.info = read_json(os.path.join(self.folder, 'info.json'))
        self.pid = self.info['pid']

    def state(self):
        return read_json(os.path.join(self.folder, 'state.json'))

    def command(self, text):
        path = os.path.join(self.folder, 'command.txt')
        with open(path, 'w') as handle:
            handle.write(text)
        wait_until(lambda: not os.path.exists(path), 3, 0.05)
        time.sleep(0.25)

    def counts(self, seconds=0.6):
        """True when the writer is running."""
        before = self.state()['counter']
        time.sleep(seconds)
        return self.state()['counter'] != before


dashboard_open = bool(find_window(APP, 'RageEngine | Dashboard', 0))


def message_boxes():
    """Texts of the native message boxes of the application."""
    return [[text_of(w)] + [text_of(c) for c in children(w)] for w in top_windows(APP) if class_of(w) == '#32770']


def section(title, function):
    print('--- ' + title, flush=True)
    try:
        function()
    except Exception:  # a broken section must not hide the others
        check(title + ': no exception', False, traceback.format_exc()[-1500:])
    boxes = message_boxes()
    check(title + ': no error box left on the screen', not boxes, boxes)
    global dashboard_open
    if dashboard_open and not find_window(APP, 'RageEngine | Dashboard', 0):
        dashboard_open = False      # nothing in the scenarios closes it: say where it went
        check(title + ': the dashboard is still there', False,
              'main window minimized %s, windows %s' % (bool(user32.IsIconic(MAIN)), [text_of(w) for w in top_windows(APP)]))
    for window in top_windows(APP):
        if class_of(window) == '#32770':
            close(window)


def access():
    data, error = server.call('get_access_status')
    return data if error is None else {'error': error}


def number(address):
    data, error = server.call('resolve_address', {'address': address})
    return int(data['address'], 16) if data else -1


# ---- the person ------------------------------------------------------------------------------------

def answer(tick=(), allow=True, expect_state=None):
    """Waits for the question window, ticks more boxes and presses a button."""
    window = find_window(APP, ASK, 10)
    if not check('the question window appears', window):
        return None
    deny = child(window, 'Deny')
    button = child(window, 'Allow selected')
    check('its buttons are there', deny and button)
    taken = (user32.GetForegroundWindow() == window, active_window(MAIN) == window)
    check('it does not take the focus', not any(taken),
          'foreground %s, active %s, mouse pointer on it %s' % (taken + (pointer_over(window),)))
    boxes = [child(window, level + ':') for level in tick]
    if boxes:
        check('the levels can be ticked after a moment', wait_until(lambda: all(enabled(b) for b in boxes), 4))
        for box in boxes:
            tick_box(box)
        check('and stay ticked', wait_until(lambda: all(checked(b) for b in boxes), 3),
              ['%s %s' % (level, checked(box)) for level, box in zip(tick, boxes)])
    if allow:
        check('Allow becomes usable after a moment', wait_until(lambda: enabled(button), 4))
    press_button(button if allow else deny)
    wait_until(lambda: not find_window(APP, ASK, 0), 5)
    check('the window closes', not find_window(APP, ASK, 0))
    return window


def press(label, seconds=8):
    """Presses a button of a message window of the application."""
    def find():
        for window in top_windows(APP):
            if user32.GetMenu(window):
                continue
            for item in children(window):
                if text_of(item).replace('&', '') == label:
                    return window, item
        return None

    found = wait_until(find, seconds)
    if not found:
        return False
    for _ in range(5):
        click(found[1])
        if wait_until(lambda: found[0] not in top_windows(APP), 1):
            return True
    return False


def request(levels, pid, reason='live test'):
    data, error = server.call('request_access', {'pid': pid, 'levels': levels, 'reason': reason})
    return data.get('result') if data else error.get('code')


def granted_levels():
    state = access()
    return sorted(state.get('levels', [])) if state.get('state') == 'granted' else []


# ---- sections --------------------------------------------------------------------------------------

first = None
kept_pointer_scan = None


def grant_flow():
    global first
    first = Target('target1')
    listed = server.ok('list_processes finds the target', 'list_processes', {'filter': 'rage_target'})
    check('with its pid', first.pid in [p['pid'] for p in listed.get('processes', [])], listed)
    check('request is pending', request(['inspect', 'modify', 'control', 'script'], first.pid) == 'pending')
    check('status says pending', access().get('state') == 'pending', access())
    check('a second, different request waits', request(['inspect'], first.pid) == 'conflict')
    window = find_window(APP, ASK, 10)
    check('the question window appears', window)
    button = child(window, 'Allow selected')
    check('Allow is not usable at once', not enabled(button))
    check('nor can a level be ticked at once',
          not any(enabled(child(window, level + ':')) for level in ('inspect', 'modify', 'control', 'script')))
    # nothing ticked by us: control and script must not come preselected
    answer()
    check('granted', wait_until(lambda: access().get('state') == 'granted', 10), access())
    check('only inspect and modify were preselected', granted_levels() == ['inspect', 'modify'], access())
    engine = server.ok('status', 'get_status').get('engine', {})
    check('RageEngine opened the process after Allow', engine.get('opened_pid') == first.pid, engine)
    server.refused('patching without control', 'patch_code', {'address': first.info['writer'], 'bytes': '90'},
                   'tier_required')
    server.refused('Lua without script', 'execute_lua', {'code': 'return 1'}, 'tier_required')
    check('asking for more is pending again', request(['analyze', 'control', 'script'], first.pid) == 'pending')
    answer(tick=('control', 'script'))
    check('all four levels', wait_until(lambda: granted_levels() == ['control', 'inspect', 'modify', 'script'], 10),
          access())


def reading():
    info = first.info
    process = server.ok('get_process_info', 'get_process_info')
    expected = (8, 'x86_64') if BITS == 64 else (4, 'x86')
    check('the target is %d bit' % BITS, info['bits'] == BITS and
          (process.get('pointer_size'), process.get('architecture')) == expected, process)
    modules = server.ok('list_modules', 'list_modules', {'filter': 'rage_target'})
    check('the program module', modules.get('total') == 1, modules)
    regions = server.ok('list_memory_regions', 'list_memory_regions', {'module': 'rage_target.exe'})
    check('regions of the module', regions.get('total', 0) >= 3, regions)
    value = int(info['value'], 16)
    chain = '[[%s]+10]+20' % info['root']
    resolved = server.ok('resolve_address of a pointer chain', 'resolve_address', {'address': chain})
    check('the chain leads to the value', int(resolved.get('address', '0'), 16) == value, resolved)
    check('with its steps', len(resolved.get('pointer_chain', [])) == 2, resolved)
    health = server.ok('read_memory', 'read_memory', {'address': info['health'], 'size': 4, 'type': 'i32'})
    check('health is 100', health.get('values') == [100] or health.get('values') == ['100'], health)
    many = server.ok('read_values', 'read_values', {'items': [
        {'address': info['money'], 'type': 'i64'}, {'address': info['speed'], 'type': 'f32'},
        {'address': info['name'], 'type': 'string_utf8', 'length': 16}, {'address': '0x10', 'type': 'i32'}]})
    rows = many.get('values', [])
    check('typed values', len(rows) == 4 and str(rows[0].get('value')) == '9000000123'
          and float(rows[1].get('value')) == 3.5 and rows[2].get('value') == 'RageTargetPlayer', rows)
    check('a bad address fails alone', 'error' in rows[3], rows)
    paged = server.ok('a long dump is paged', 'read_memory', {'address': 'rage_target.exe', 'size': 9000})
    check('with a cursor', paged.get('next_cursor') and paged.get('bytes_read') == 4096, list(paged))
    code = server.ok('disassemble', 'disassemble', {'address': info['writer'], 'count': 2})
    lines = code.get('instructions', [])
    check('the writer increments', lines and lines[0]['instruction'].lower().startswith('inc'), lines)
    built = server.ok('assemble', 'assemble', {'address': info['writer'], 'instructions': ['nop', 'ret']})
    check('bytes of nop, ret', built.get('bytes') == '90 C3', built)
    symbols = server.ok('find_symbols', 'find_symbols', {'query': 'GetTickCount', 'module': 'kernel32.dll'})
    check('exports found', symbols.get('symbols'), symbols)
    units = info['units']
    fields = server.ok('dissect_structure', 'dissect_structure', {'address': units[0], 'size': 32})
    check('fields guessed', fields.get('fields'), fields)
    diff = server.ok('compare_structures', 'compare_structures',
                     {'addresses': units, 'size': 32, 'only_differences': True})
    check('the life field differs', any(f['offset'] == 4 for f in diff.get('fields', [])), diff)
    one = server.ok('snapshot_memory', 'snapshot_memory', {'address': info['health'], 'size': 4, 'name': 'before'})
    first.command('hit')
    two = server.ok('snapshot again', 'snapshot_memory', {'address': info['health'], 'size': 4, 'name': 'after'})
    changed = server.ok('compare_snapshots', 'compare_snapshots', {'a': one.get('id'), 'b': two.get('id')})
    check('the hit shows', changed.get('changed_bytes', 0) >= 1, changed)
    first.command('heal')
    for uri in ('rageengine://modules', 'rageengine://table', 'rageengine://memory/' + info['health'].replace('+', '%2B')
                + '?size=16', 'rageengine://disasm/' + info['writer'].replace('+', '%2B') + '?count=2'):
        reply = server.rpc('resources/read', {'uri': uri})
        check('resource ' + uri.split('?')[0], reply.get('result', {}).get('contents', [{}])[0].get('text'), reply)


def scanning():
    info = first.info
    health = number(info['health'])

    def addresses(data):
        return [int(r['address'], 16) for r in data.get('results', data.get('first_results', data.get('matches', [])))]

    money = server.job(server.ok('scan_start exact i64', 'scan_start',
                                 {'type': 'i64', 'value': '9000000123', 'module': 'rage_target.exe'}))
    check('finds the money', number(info['money']) in addresses(money), money)
    server.ok('scan_close', 'scan_close', {'scan_id': money.get('scan_id')})

    unknown = server.job(server.ok('scan_start unknown', 'scan_start',
                                   {'type': 'i32', 'comparison': 'unknown', 'module': 'rage_target.exe'}))
    scan = unknown.get('scan_id')
    first.command('hit')
    less = server.job(server.ok('scan_next decreased', 'scan_next', {'scan_id': scan, 'comparison': 'decreased'}))
    check('something decreased', less.get('found', 0) >= 1, less)
    first.command('hit')
    exact = server.job(server.ok('scan_next exact', 'scan_next', {'scan_id': scan, 'comparison': 'exact', 'value': 86}))
    results = server.ok('scan_results', 'scan_results', {'scan_id': scan})
    check('health is found', health in addresses(results), results)
    check('with its previous value', any('previous' in r for r in results.get('results', [])), results)
    undone = server.ok('scan_undo', 'scan_undo', {'scan_id': scan})
    check('back to the earlier results', undone.get('found', 0) >= exact.get('found', 0), undone)
    server.ok('scan_close', 'scan_close', {'scan_id': scan})
    server.refused('a closed scan is gone', 'scan_results', {'scan_id': scan}, 'not_found')
    first.command('heal')

    signed = server.job(server.ok('signed greater', 'scan_start', {'type': 'i32', 'comparison': 'greater',
                                                                   'value': '-1', 'module': 'rage_target.exe'}))
    check('positive values match', signed.get('found', 0) > 0, signed)
    between = server.job(server.ok('scan_next between', 'scan_next', {
        'scan_id': signed.get('scan_id'), 'comparison': 'between', 'value': 99, 'value2': 101}))
    check('between 99 and 101', between.get('found', 0) >= 1, between)
    server.ok('scan_close', 'scan_close', {'scan_id': signed.get('scan_id')})
    text = server.job(server.ok('text scan', 'scan_start', {'type': 'string_utf8', 'value': 'RageTargetPlayer',
                                                            'module': 'rage_target.exe'}))
    check('finds the name', number(info['name']) in addresses(text), text)
    server.ok('scan_close', 'scan_close', {'scan_id': text.get('scan_id')})

    every = server.job(server.ok('scan of all types', 'scan_start',
                                 {'type': 'all', 'value': '9000000123', 'module': 'rage_target.exe'}))
    check('the money among all types', number(info['money']) in addresses(every), every)
    listed = server.ok('its results', 'scan_results', {'scan_id': every.get('scan_id')})
    check('with the matching type', all(r.get('type') in ('i32', 'i64', 'f32', 'f64') for r in listed.get('results', [])), listed)
    server.ok('scan_close', 'scan_close', {'scan_id': every.get('scan_id')})
    group = server.job(server.ok('grouped scan', 'scan_start', {
        'type': 'grouped', 'value': 'BS:64 OOO:4 4:100 8:9000000123 f:3.5', 'module': 'rage_target.exe'}))
    check('finds the three values together', group.get('found', 0) >= 1, group)
    listed = server.ok('grouped results', 'scan_results', {'scan_id': group.get('scan_id')})
    near = [a for a in addresses(listed) if abs(a - number(info['health'])) < 64]
    check('at the right place', near, listed)
    server.ok('scan_close', 'scan_close', {'scan_id': group.get('scan_id')})

    pattern = 'B8 45 47 ?? 52 B8 EE 7B 33 31'
    found = server.job(server.ok('aob_scan', 'aob_scan', {'pattern': pattern, 'module': 'rage_target.exe'}))
    check('the signature is unique and in place', found.get('unique') and
          addresses(found) == [number(info['signature'])], found)
    signature = server.ok('aob_signature', 'aob_signature', {'address': info['writer']})
    again = server.job(server.ok('aob_scan of it', 'aob_scan',
                                 {'pattern': signature.get('pattern'), 'module': 'rage_target.exe'}))
    check('it leads back', addresses(again) and addresses(again)[0] + signature.get('offset', 0)
          == number(info['writer']), (signature, again))


def pointers():
    info = first.info
    started = server.job(server.ok('pointer_scan_start', 'pointer_scan_start', {
        'address': info['value'], 'module': 'rage_target.exe', 'max_depth': 3, 'max_offset': 256}), 120)
    scan = started.get('scan_id')
    paths = [p['expression'].lower() for p in started.get('paths', [])]
    wanted = ('[[%s]+10]+20' % info['root']).lower()
    check('finds the chain', wanted in paths, paths)
    again = server.ok('pointer_scan_rescan', 'pointer_scan_rescan', {'scan_id': scan, 'address': info['value']})
    check('which still holds', again.get('found', 0) >= 1, again)
    global kept_pointer_scan
    server.ok('pointer_scan_results', 'pointer_scan_results', {'scan_id': scan})
    kept_pointer_scan = scan


def writing():
    info = first.info
    server.refused('expected_old guards the write', 'write_memory',
                   {'address': info['health'], 'type': 'i32', 'value': 5, 'expected_old': 1}, 'conflict')
    done = server.ok('write_memory', 'write_memory',
                     {'address': info['health'], 'type': 'i32', 'value': 250, 'expected_old': 100})
    check('old value returned', str(done.get('old_value')) == '100', done)
    check('the process sees it', wait_until(lambda: first.state()['health'] == 250, 3), first.state())
    changes = server.ok('list_changes', 'list_changes')
    check('the change is listed', any(c['change_id'] == done.get('change_id') for c in changes.get('changes', [])),
          changes)
    server.ok('undo_change', 'undo_change', {'change_id': done.get('change_id')})
    check('the value is back', wait_until(lambda: first.state()['health'] == 100, 3), first.state())
    # the person's button
    server.ok('another write', 'write_memory', {'address': info['health'], 'type': 'i32', 'value': 321})
    check('Undo AI changes in the menu', invoke_menu(MAIN, 'MCP', 'Undo AI changes'))
    check('it asks first', press('Yes'))
    check('and reports', press('OK'))
    check('the value is back again', wait_until(lambda: first.state()['health'] == 100, 3), first.state())


def table():
    info = first.info
    added = server.ok('table_add with value', 'table_add', {'description': 'health', 'address': info['health'],
                                                            'type': 'i32', 'value': 500})
    entry = added.get('entry', {})
    check('written through the table', wait_until(lambda: first.state()['health'] == 500, 3), first.state())
    frozen = server.ok('table_update freeze', 'table_update', {'id': entry.get('id'), 'value': 100, 'freeze': True})
    check('it is active', frozen.get('entry', {}).get('active'), frozen)
    first.command('hit')
    check('a frozen value stays', wait_until(lambda: first.state()['health'] == 100, 3), first.state())
    server.ok('unfreeze', 'table_update', {'id': entry.get('id'), 'active': False})
    first.command('hit')
    time.sleep(0.5)
    check('and changes again after', first.state()['health'] == 93, first.state())
    first.command('heal')
    pointer = server.ok('table_add pointer', 'table_add', {'description': 'chain', 'address': info['root'],
                                                           'offsets': ['10', '20'], 'type': 'i32'})
    check('the pointer entry resolves', int(pointer.get('entry', {}).get('resolved', '0'), 16)
          == int(info['value'], 16) and str(pointer.get('entry', {}).get('value')) == '424242', pointer)
    listed = server.ok('table_list', 'table_list')
    check('both entries listed', listed.get('total') == 2, listed)
    removed = server.ok('table_remove', 'table_remove', {'id': pointer.get('entry', {}).get('id')})
    server.ok('undo the removal', 'undo_change', {'change_id': removed.get('change_id')})
    listed = server.ok('table_list after undo', 'table_list')
    check('the entry is back with its offsets', listed.get('total') == 2 and
          any(e.get('offsets') == ['10', '20'] for e in listed.get('entries', [])), listed)
    server.ok('table_save', 'table_save', {'name': 'mcp_test', 'overwrite': True})
    check('the file is in the tables folder', os.path.exists(os.path.join(WORK, 'tables', 'mcp_test.CT')))
    server.refused('no silent overwrite', 'table_save', {'name': 'mcp_test'}, 'conflict')
    server.refused('no path in a table name', 'table_save', {'name': '..\\x'}, 'invalid_argument')
    server.ok('table_load merge', 'table_load', {'name': 'mcp_test', 'merge': True})
    listed = server.ok('table_list after merge', 'table_list')
    check('entries merged', listed.get('total') == 4, listed)
    for entry in reversed(listed.get('entries', [])):
        server.call('table_remove', {'id': entry['id']})


def code():
    info = first.info
    script = '[ENABLE]\nalloc(mcpmem,256)\nregistersymbol(mcpmem)\nmcpmem:\ndd 12345678\n' \
             '[DISABLE]\ndealloc(mcpmem)\nunregistersymbol(mcpmem)\n'
    checked = server.ok('aa_check', 'aa_check', {'script': script})
    check('the script is valid', checked.get('valid'), checked)
    wrong = server.ok('aa_check of a wrong script', 'aa_check',
                      {'script': '[ENABLE]\n%s:\nbogus eax\n[DISABLE]\n' % info['writer']})
    check('is invalid with a reason', wrong.get('valid') is False and wrong.get('error'), wrong)
    enabled_ = server.ok('aa_enable', 'aa_enable', {'script': script})
    value = server.ok('the symbol works', 'read_memory', {'address': 'mcpmem', 'size': 4, 'type': 'i32'})
    check('with the data of the script', str(value.get('values', [''])[0]) == '305419896', value)
    server.ok('aa_disable', 'aa_disable', {'handle': enabled_.get('handle')})
    server.refused('the symbol is gone', 'resolve_address', {'address': 'mcpmem'}, 'invalid_address')

    server.ok('register_symbol', 'register_symbol', {'name': 'mcp.health', 'address': info['health']})
    check('the name resolves', number('mcp.health') == number(info['health']))

    check('the writer runs', first.counts())
    original = server.ok('original bytes', 'read_memory', {'address': info['writer'], 'size': 8, 'type': 'bytes'})
    patched = server.ok('patch_code', 'patch_code', {'address': info['writer'], 'instructions': ['nop']})
    check('whole instructions replaced', patched.get('new_bytes', '').startswith('90 90'), patched)
    check('the writer is silenced', not first.counts())
    server.ok('undo the patch', 'undo_change', {'change_id': patched.get('change_id')})
    check('and runs again', first.counts())
    restored = server.ok('bytes after the undo', 'read_memory', {'address': info['writer'], 'size': 8, 'type': 'bytes'})
    check('are the original ones', restored.get('values') == original.get('values'), (original, restored))
    server.refused('expected guards a patch', 'patch_code',
                   {'address': info['writer'], 'bytes': '90', 'expected': '12 34'}, 'conflict')

    for kind in ('aob', 'code'):
        made = server.ok('aa_generate_injection ' + kind, 'aa_generate_injection',
                         {'address': info['writer'], 'kind': kind, 'symbol': 'mcp_inject'})
        injected = server.ok('aa_enable of it (%s)' % kind, 'aa_enable', {'script': made.get('script', '')})
        check('injected code keeps the program working (%s)' % kind, first.counts())
        server.ok('aa_disable (%s)' % kind, 'aa_disable', {'handle': injected.get('handle')})
        check('still working (%s)' % kind, first.counts())

    memory = server.ok('allocate_memory', 'allocate_memory', {'size': 4096, 'near': info['writer']})
    check('close enough for a jump', abs(int(memory.get('address', '0'), 16) - number(info['writer'])) < 2 ** 31,
          memory)
    server.ok('free_memory', 'free_memory', {'address': memory.get('address')})
    server.ok('pause_process', 'pause_process')
    check('paused', not first.counts())
    server.ok('resume_process', 'resume_process')
    check('resumed', first.counts())


def debugging():
    info = first.info
    watch = server.ok('watch_start writes', 'watch_start', {'kind': 'writes', 'address': info['counter'], 'size': 4})
    time.sleep(1.5)
    results = server.ok('watch_results', 'watch_results', {'watch_id': watch.get('watch_id')})
    writer = number(info['writer'])
    check('the writing instruction is found', any(int(i['address'], 16) == writer
                                                  for i in results.get('instructions', [])), results)
    check('with count and registers', results.get('total_hits', 0) > 3 and
          ('RIP' if BITS == 64 else 'EIP') in results.get('instructions', [{}])[0].get('registers', ''), results)
    server.ok('watch_stop', 'watch_stop', {'watch_id': watch.get('watch_id')})
    check('the program still runs', first.counts())
    for kind, address in (('accesses', info['counter']), ('execute', info['writer'])):
        watch = server.ok('watch_start ' + kind, 'watch_start', {'kind': kind, 'address': address, 'size': 4})
        time.sleep(1.0)
        results = server.ok('watch_stop ' + kind, 'watch_stop', {'watch_id': watch.get('watch_id')})
        check('%s saw the writer' % kind, any(int(i['address'], 16) == writer
                                               for i in results.get('instructions', [])), results)
    server.ok('debug_break', 'debug_break', {'address': info['writer']})

    def stopped():
        data, _ = server.call('debug_context')
        return data

    context = wait_until(stopped, 8, 0.3) or {}
    check('stopped at the instruction', int(context.get('address', '0'), 16) == writer, context)
    check('with registers', ('RAX' if BITS == 64 else 'EAX') in context.get('registers', {}), context)
    server.ok('debug_step', 'debug_step')
    after = wait_until(lambda: (lambda d: d if d and int(d['address'], 16) != writer else None)(stopped()), 8, 0.3)
    check('one instruction further', after, after)
    server.ok('debug_continue', 'debug_continue')
    check('running again', wait_until(lambda: first.counts(0.4), 5))
    status = server.ok('debugger status', 'debugger', {'action': 'status'})
    check('attached by the client', status.get('attached') and status.get('attached_by_you'), status)
    server.ok('debugger detach', 'debugger', {'action': 'detach'})
    check('the program survives the detach', first.counts() and first.process.poll() is None)


def lua():
    done = server.ok('execute_lua', 'execute_lua', {'code': 'print("hello") return 6*7, getOpenedProcessID()'})
    check('output and return values', done.get('ok') and 'hello' in done.get('output', '')
          and done.get('returns') == ['42', str(first.pid)], done)
    slow = server.ok('execute_lua with a loop', 'execute_lua', {'code': 'while true do pcall(function() end) end',
                                                                'timeout_s': 2})
    check('stopped by the time limit', slow.get('ok') is False and slow.get('timed_out'), slow)
    # CE evaluates unknown symbols as Lua: that must never happen for client text
    server.ok('define a Lua global', 'execute_lua', {'code': 'MCPLUAPROBE = 0x1234'})
    server.refused('a Lua name is not an address', 'resolve_address', {'address': 'MCPLUAPROBE'}, 'invalid_address')
    server.refused('nor a Lua call', 'resolve_address', {'address': "os.execute'calc'"}, 'invalid_address')
    server.refused('nor a $ variable', 'read_memory', {'address': '$MCPLUAPROBE'}, 'invalid_address')
    server.refused('nor a scan value', 'scan_start', {'type': 'i32', 'value': 'MCPLUAPROBE'}, 'invalid_argument')
    server.refused('nor a table address', 'table_add', {'address': 'MCPLUAPROBE+0', 'offsets': ['(1)']},
                   'invalid_argument')


def busy():
    check('open the settings (a modal dialog)', invoke_menu(MAIN, 'RageEngine', 'RageEngine settings'))
    window = find_window(APP, 'RageEngine settings', 10)
    check('settings open', window)
    server.refused('engine tools wait behind a dialog', 'read_memory', {'address': first.info['health']}, 'busy_ui')
    server.ok('status still answers', 'get_status')
    close(window)
    check('settings closed', wait_until(lambda: not find_window(APP, 'RageEngine settings', 0), 5))
    server.ok('and reading works again', 'read_memory', {'address': first.info['health'], 'size': 4})


def revocation():
    info = first.info
    entry = server.ok('a freeze to be undone by revocation', 'table_add',
                      {'description': 'frozen', 'address': info['health'], 'type': 'i32', 'value': 100,
                       'freeze': True}).get('entry', {})
    server.ok('a pause to be undone', 'pause_process')
    check('Revoke AI access in the menu', invoke_menu(MAIN, 'MCP', 'Revoke AI access'))
    check('access is gone', wait_until(lambda: access().get('state') == 'revoked', 5), access())
    check('the pause ended with it', wait_until(lambda: first.counts(0.4), 5))
    first.command('hit')
    time.sleep(0.5)
    check('the freeze ended with it', first.state()['health'] == 93, first.state())
    first.command('heal')
    status = server.ok('status', 'get_status')
    check('the debugger is detached', status.get('engine', {}).get('debugger_attached') is False, status)
    server.refused('reading after revocation', 'read_memory', {'address': info['health']}, 'no_access')
    server.refused('writing after revocation', 'write_memory',
                   {'address': info['health'], 'type': 'i32', 'value': 1}, 'no_access')

    # revoking while a watch is running: the debugger leaves and nothing of the watch stays behind
    for round_ in range(4):
        check('ask for control', request(['control'], first.pid) == 'pending')
        answer(tick=('control',))
        check('control granted', wait_until(lambda: 'control' in granted_levels(), 10), access())
        server.ok('watch_start', 'watch_start', {'kind': 'writes', 'address': info['counter'], 'size': 4})
        time.sleep(0.4)
        check('revoke with the watch active', invoke_menu(MAIN, 'MCP', 'Revoke AI access'))
        check('revoked', wait_until(lambda: access().get('state') == 'revoked', 5), access())
        time.sleep(0.6)
        boxes = [text_of(w) for w in top_windows(first.pid)]
        if not check('the program keeps running (round %d)' % round_, first.counts() and not boxes, boxes):
            break

    # a refusal, and the pause that follows it
    check('ask again', request(['inspect'], first.pid) == 'pending')
    answer(allow=False)
    check('denied', wait_until(lambda: access().get('state') == 'denied', 5), access())
    check('asking right again is refused', request(['inspect'], first.pid) == 'no_access')
    server.refused('and nothing is readable', 'read_memory', {'address': info['health']}, 'no_access')

    # the person allows from the menu: inspect only, preselected
    check('Allow AI on this process in the menu', invoke_menu(MAIN, 'MCP', 'Allow AI on this process'))
    window = find_window(APP, GRANT, 10)
    check('grant window', window)
    press_button(child(window, 'Allow'))
    check('inspect only', wait_until(lambda: granted_levels() == ['inspect'], 5), access())
    server.ok('reading works', 'read_memory', {'address': info['health'], 'size': 4})
    server.refused('writing does not', 'write_memory', {'address': info['health'], 'type': 'i32', 'value': 1},
                   'tier_required')

    # the status bar segment revokes
    bar = next((c for c in children(MAIN) if 'statusbar' in class_of(c).lower()), None)
    if check('status bar found', bar):
        time.sleep(1.5)
        scale = user32.GetDpiForWindow(MAIN) / 96.0
        point = (int(340 * scale) & 0xFFFF) | (8 << 16)
        user32.PostMessageW(bar, 0x201, 1, point)
        user32.PostMessageW(bar, 0x202, 0, point)
        check('a click on it revokes', wait_until(lambda: access().get('state') == 'revoked', 5), access())

    # tables that carry code need the script level
    os.makedirs(os.path.join(WORK, 'tables'), exist_ok=True)
    marker = os.path.join(WORK, 'table-lua-ran.txt')
    with open(os.path.join(WORK, 'tables', 'lua.CT'), 'w') as handle:
        handle.write('<?xml version="1.0" encoding="utf-8"?><CheatTable CheatEngineTableVersion="45">'
                     '<LuaScript>io.open([[%s]],"w"):close()</LuaScript></CheatTable>' % marker)
    check('ask for modify', request(['inspect', 'modify'], first.pid) == 'pending')
    answer()
    check('granted again', wait_until(lambda: granted_levels() == ['inspect', 'modify'], 10), access())
    server.refused('a table with Lua', 'table_load', {'name': 'lua', 'merge': True}, 'tier_required')
    check('its Lua did not run', not os.path.exists(marker))
    server.refused('an AA entry with Lua', 'table_add', {'script': '[ENABLE]\n{$lua}\n[DISABLE]\n'},
                   'tier_required')


def process_changes():
    global first
    # process exit
    first.command('quit')
    first.process.wait(10)
    check('the end of the process revokes', wait_until(lambda: access().get('ended_because') == 'process_exited', 5),
          access())
    server.refused('calls say so', 'read_memory', {'address': '0x10000'}, 'process_exited')

    # another process: a new request moves the grant, and so does RageEngine opening something else
    second = Target('target2')
    third = Target('target3')
    check('ask for the new process', request(['inspect', 'script'], second.pid) == 'pending')
    answer(tick=('script',))
    check('granted on it', wait_until(lambda: access().get('target', {}).get('pid') == second.pid, 10), access())
    restarted = server.ok('pointer_scan_rescan after the restart', 'pointer_scan_rescan',
                          {'scan_id': kept_pointer_scan, 'address': second.info['value']})
    wanted = ('[[%s]+10]+20' % second.info['root']).lower()
    check('the chain is found again in the new process',
          wanted in [p['expression'].lower() for p in restarted.get('paths', [])], restarted)
    server.ok('pointer_scan_close', 'pointer_scan_close', {'scan_id': kept_pointer_scan})
    check('ask to move to a third', request(['inspect'], third.pid) == 'pending')
    answer()
    check('the grant moved', wait_until(lambda: access().get('target', {}).get('pid') == third.pid, 10), access())
    check('and dropped the script level', granted_levels() == ['inspect'], access())
    check('ask for script there', request(['script'], third.pid) == 'pending')
    answer(tick=('script',))
    check('granted', wait_until(lambda: 'script' in granted_levels(), 10), access())
    server.ok('Lua opens another process', 'execute_lua', {'code': 'openProcess(%d)' % second.pid})
    check('which revokes', wait_until(lambda: access().get('ended_because') == 'process_changed', 5), access())
    server.refused('calls say so', 'read_memory', {'address': '0x10000'}, 'process_changed')


def audit():
    items = server.ok('get_tool_history', 'get_tool_history', {'limit': 100}).get('items', [])
    check('errors are logged', {'ok', 'error'} <= {i['status'] for i in items}, {i['status'] for i in items})
    refused = server.ok('history filtered', 'get_tool_history', {'limit': 100, 'filter': 'denied'}).get('items', [])
    check('and refusals', refused, refused)
    check('the token is nowhere in it', server.token not in str(items))


def closing():
    """The application closes while the client has a watch, a freeze and a scan going."""
    target = Target('target9')
    check('ask for everything but Lua', request(['inspect', 'modify', 'control'], target.pid) == 'pending')
    answer(tick=('control',))
    check('granted', wait_until(lambda: granted_levels() == ['control', 'inspect', 'modify'], 10), access())
    server.ok('watch', 'watch_start', {'kind': 'writes', 'address': target.info['counter'], 'size': 4})
    server.ok('freeze', 'table_add', {'description': 'frozen', 'address': target.info['health'], 'type': 'i32',
                                      'value': 100, 'freeze': True})
    server.job(server.ok('scan', 'scan_start', {'type': 'i32', 'comparison': 'unknown'}))
    check('the program runs under the debugger', target.counts())
    close(MAIN)

    def gone():
        windows = top_windows(APP)
        for window in windows:    # "save the table?"
            for item in children(window):
                if text_of(item).replace('&', '') == 'No':
                    click(item)
        return not windows

    check('every window closes', wait_until(gone, 20, 0.5), [text_of(w) for w in top_windows(APP)])
    check('the debugged program survives', wait_until(lambda: target.process.poll() is None and target.counts(), 10),
          (target.process.poll(), [text_of(w) for w in top_windows(target.pid)]))
    target.command('hit')
    time.sleep(0.5)
    check('and is not frozen any more', target.state()['health'] == 93, target.state())
    check('the session file is gone', wait_until(lambda: not os.path.exists(server.session_file), 10))


# ---- opt-in auto-approval ----------------------------------------------------------------------------

SETTINGS = 'RageEngine settings'
APPROVE = 'Auto-approve AI access requests'
SCRIPT = 'Also auto-approve script'
MANAGER = 'RageEngine | MCP Manager'


def checked(box):
    return send(box, 0xF0) == 1                                      # BM_GETCHECK


def required(window, title):
    """The window, or the end of the scenario: everything after it would act on nothing."""
    if not window:
        raise AssertionError('"%s" did not appear; windows of the program: %s; main window enabled: %s'
                             % (title, [text_of(w) for w in top_windows(APP)], enabled(MAIN)))
    return window


def open_settings():
    check('open the settings', invoke_menu(MAIN, 'RageEngine', 'RageEngine settings'))
    window = required(find_window(APP, SETTINGS, 10), SETTINGS)
    search = wait_until(lambda: next((c for c in children(window) if class_of(c) == 'Edit'), None), 5)
    text = ctypes.create_unicode_buffer('approve')
    send(search, 0x0C, 0, ctypes.addressof(text))                     # WM_SETTEXT: the search box
    first_box = child(window, APPROVE)
    second_box = child(window, SCRIPT)
    check('the two options are found', first_box and second_box)
    return window, first_box, second_box


def warning():
    """The text of the confirmation box that is up."""
    def find():
        for window in top_windows(APP):
            if class_of(window) == '#32770':
                text = ' '.join(text_of(c) for c in children(window))
                if 'auto-approv' in text:
                    return text
        return None

    return wait_until(find, 3) or ''


def tick(box, reply):
    """Clicks an option, answers its warning with "Yes" or "No" and returns the warning."""
    press_button(box)
    text = warning()
    check('it asks before switching on', text)
    for up in top_windows(APP):
        if class_of(up) == '#32770':
            save_picture(up, 'warning-script' if 'Lua' in text else 'warning')
    check('answering ' + reply, press(reply))
    time.sleep(0.3)
    return text


def close_settings(window):
    press_button(child(window, 'OK'))
    check('settings saved and closed', wait_until(lambda: not find_window(APP, SETTINGS, 0), 5))


def approval():
    return access().get('auto_approval')


def indicator():
    """True when the last panel of the status bar stands out: auto-approval, not the version."""
    return accented(MAIN, APP, 2)


def no_window_until(condition, seconds=8):
    """Waits for the condition; False when the question window showed up meanwhile."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if find_window(APP, ASK, 0):
            return False
        if condition():
            time.sleep(0.4)
            return not find_window(APP, ASK, 0)
        time.sleep(0.05)
    return False


def saved_settings():
    path = os.path.join(os.path.dirname(server.session_file), '..', '..', 'RageEngine', 'settings.json')
    values = read_json(path)['values']
    return values.get('mcp.auto_approve'), values.get('mcp.auto_approve_script')


def manager_page():
    """Opens the MCP Manager on its AI Access page."""
    invoke_menu(MAIN, 'MCP', 'MCP Manager')
    window = required(find_window(APP, MANAGER, 10), MANAGER)

    def tree():
        found = [c for c in children(window) if class_of(c) == 'Window' and user32.IsWindowVisible(c)]
        return min(found, key=width_of) if found else None

    control = wait_until(tree, 5)
    key(control, 0x24)                  # Home
    for _ in range(3):
        key(control, 0x28)              # Down
    time.sleep(1.5)                     # the page refreshes on a timer
    return window, child(window, 'Turn off auto-approval'), child(window, 'Resume auto-approval')


def auto_approval():
    target = Target('target_auto')
    # off by default: asked as before
    check('auto-approval is off by default', approval() == 'off', access())
    check('no indicator in the status bar', not indicator())
    check('a request is pending', request(['inspect'], target.pid) == 'pending')
    check('and the window asks', find_window(APP, ASK, 10))
    server.ok('the client gives up', 'release_access')
    check('the window closes', wait_until(lambda: not find_window(APP, ASK, 0), 5))

    # a dialog opened while the question is the active window (the person clicked it, or another
    # program had the desktop when it came up) must not go away with the question
    check('ask again', request(['inspect'], target.pid) == 'pending')
    question = required(find_window(APP, ASK, 10), ASK)
    activate(question)
    check('the question is the active window', active_window(MAIN) == question)
    dialog, _, _ = open_settings()
    server.ok('and the client gives up', 'release_access')
    check('the question closes', wait_until(lambda: not user32.IsWindow(question), 5))
    time.sleep(0.5)
    check('the settings window stays', find_window(APP, SETTINGS, 0) == dialog)
    close(dialog)
    check('and the main window works again',
          wait_until(lambda: not find_window(APP, SETTINGS, 0) and enabled(MAIN), 5),
          [text_of(w) for w in top_windows(APP)])

    # switching it on in the settings takes a warning and a yes
    window, approve, script = open_settings()
    check('the script option needs the first', not enabled(script))
    save_picture(window, 'settings-off')
    text = tick(approve, 'No')
    check('the warning says what it allows', 'without asking' in text and 'password managers' in text, text)
    check('No leaves it off', not checked(approve) and not enabled(script))
    tick(approve, 'Yes')
    check('Yes ticks it', checked(approve) and enabled(script) and not checked(script))
    close_settings(window)
    check('on', wait_until(lambda: approval() == 'on', 5), access())
    check('saved without script', saved_settings() == (True, False), saved_settings())
    check('the status bar shows it', wait_until(indicator, 5))
    save_picture(MAIN, 'auto-on')
    window, off, resume = manager_page()
    check('the AI Access page offers to turn it off', off and enabled(off) and not enabled(resume))
    save_picture(window, 'access-page-on')
    close(window)

    # granted without a window
    check('request', request(['inspect', 'modify'], target.pid) == 'pending')
    check('granted without asking',
          no_window_until(lambda: granted_levels() == ['inspect', 'modify']), access())
    check('marked automatic in the status', access().get('approved_automatically') is True, access())
    check('the process was opened',
          server.ok('status', 'get_status').get('engine', {}).get('opened_pid') == target.pid)
    server.ok('and can be read', 'read_memory', {'address': target.info['health'], 'size': 4})
    log = server.ok('history', 'get_tool_history', {'limit': 100, 'filter': 'auto'}).get('items', [])
    check('the log marks it', any(i['client'] == 'auto' and 'auto-approved' in i['summary'] for i in log), log)

    # script: not with the first option alone; what is missing is asked
    check('asking for script too', request(['inspect', 'script'], target.pid) == 'pending')
    check('the person is asked for it', find_window(APP, ASK, 10))
    server.ok('release', 'release_access')
    check('the window closes', wait_until(lambda: not find_window(APP, ASK, 0), 5))
    check('a client release does not suspend', approval() == 'on', access())
    check('everything at once', request(['inspect', 'script'], target.pid) == 'pending')
    check('only the rest is granted', no_window_until(lambda: granted_levels() == ['inspect']), access())
    server.refused('no Lua', 'execute_lua', {'code': 'return 1'}, 'tier_required')

    # protected processes stay refused
    check('the system process', request(['inspect'], 4) == 'no_access')
    check('RageEngine itself', request(['inspect'], APP) == 'no_access')

    # the second option
    server.ok('release', 'release_access')
    window, approve, script = open_settings()
    text = tick(script, 'No')
    check('the script warning is plain', 'full access to this PC' in text, text)
    check('No leaves script off', not checked(script) and checked(approve))
    tick(script, 'Yes')
    save_picture(window, 'settings-on')
    close_settings(window)
    check('on with script', wait_until(lambda: approval() == 'on_with_script', 5), access())
    check('the status bar shows it', wait_until(indicator, 5))
    save_picture(MAIN, 'auto-on-script')
    check('request with script', request(['inspect', 'script'], target.pid) == 'pending')
    check('granted with script, no window',
          no_window_until(lambda: granted_levels() == ['inspect', 'script']), access())
    server.ok('Lua runs', 'execute_lua', {'code': 'return 1'})

    # a revoke by the person sticks
    time.sleep(1.5)
    check('revoke from the menu', invoke_menu(MAIN, 'MCP', 'Revoke AI access'))
    check('revoked and suspended', wait_until(lambda: access().get('state') == 'revoked'
                                              and approval() == 'suspended', 5), access())
    check('the status bar still shows it', wait_until(indicator, 5))
    save_picture(MAIN, 'auto-suspended')
    check('asking again', request(['inspect'], target.pid) == 'pending')
    check('now goes to the person', find_window(APP, ASK, 10))
    time.sleep(1.0)
    check('and stays unanswered', access().get('state') == 'pending', access())
    server.ok('release', 'release_access')

    # resume from the AI Access page
    window, off, resume = manager_page()
    check('Resume is offered', resume and enabled(resume))
    save_picture(window, 'access-page-suspended')
    press_button(resume)
    check('it warns again', warning())
    check('yes', press('Yes'))
    check('and about script', 'full access' in warning())
    check('yes', press('Yes'))
    check('resumed', wait_until(lambda: approval() == 'on_with_script', 5), access())
    close(window)
    check('granted by itself again', request(['inspect'], target.pid) == 'pending'
          and no_window_until(lambda: granted_levels() == ['inspect']), access())

    # a restart of the server ends a suspension too
    time.sleep(1.5)
    check('revoke', invoke_menu(MAIN, 'MCP', 'Revoke AI access'))
    check('suspended', wait_until(lambda: approval() == 'suspended', 5), access())
    check('stop the server', invoke_menu(MAIN, 'MCP', 'Stop MCP Server'))
    wait_until(lambda: not os.path.exists(server.session_file), 10)
    check('start it again', invoke_menu(MAIN, 'MCP', 'Start MCP Server'))
    wait_until(lambda: os.path.exists(server.session_file), 10)
    time.sleep(0.5)
    server.reload()
    check('on again after the restart', approval() == 'on_with_script', access())

    # off from the status bar
    time.sleep(1.5)
    click_status(MAIN, APP, 2)
    check('a click on the indicator turns it off', wait_until(lambda: approval() == 'off', 5), access())
    check('and saves it', saved_settings() == (False, False), saved_settings())
    check('the indicator is gone', wait_until(lambda: not indicator(), 5))
    check('asked again', request(['inspect'], target.pid) == 'pending' and find_window(APP, ASK, 10))
    server.ok('release', 'release_access')

    # off from the AI Access page
    window, approve, script = open_settings()
    tick(approve, 'Yes')
    close_settings(window)
    check('on again', wait_until(lambda: approval() == 'on', 5), access())
    window, off, resume = manager_page()
    press_button(off)
    check('turned off from the page', wait_until(lambda: approval() == 'off', 5), access())
    close(window)

    # unticking the first option takes the second with it
    window, approve, script = open_settings()
    tick(approve, 'Yes')
    tick(script, 'Yes')
    press_button(approve)
    check('script goes with it', wait_until(lambda: not checked(script) and not enabled(script), 3))
    close_settings(window)
    check('both off', approval() == 'off' and saved_settings() == (False, False), saved_settings())


if 'auto' in sys.argv[5:]:
    try:
        section('auto-approval', auto_approval)
    finally:
        for target in targets:
            if target.process.poll() is None:
                target.process.kill()
    finish()

if 'closing' in sys.argv[5:]:
    try:
        section('closing with a grant', closing)
    finally:
        for target in targets:
            if target.process.poll() is None:
                target.process.kill()
    finish()

try:
    section('access request', grant_flow)
    section('reading', reading)
    section('scans', scanning)
    section('pointer scan', pointers)
    section('writes', writing)
    section('address table', table)
    section('code', code)
    section('debugger', debugging)
    section('lua', lua)
    section('busy', busy)
    section('revocation', revocation)
    section('process changes', process_changes)
    section('audit', audit)
finally:
    for target in targets:
        if target.process.poll() is None:
            target.process.kill()
finish()
