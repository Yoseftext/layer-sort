#!/usr/bin/env python3
"""Cooperative, on-demand admission advice; never starts or stops tasks."""
from __future__ import annotations

import argparse
import base64
import binascii
import importlib.util
import json
import os
import stat
import time
import re
import sys
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]
ID = re.compile(r'[A-Za-z0-9][A-Za-z0-9_-]{0,63}\Z')
TOKEN = re.compile(r'[A-Za-z0-9_-]{1,1400}\Z')
FIELDS = {'id', 'priority', 'phone_mutation', 'writes', 'depends_on', 'minutes'}


def checked_id(value):
    if not isinstance(value, str) or not ID.fullmatch(value):
        raise ValueError('invalid identifier')
    return value


def claim(value):
    if not isinstance(value, str) or len(value) > 512 or value.count(':') != 1:
        raise ValueError('invalid write claim')
    tree, name = value.split(':')
    checked_id(tree)
    if not name or name.startswith('/') or any(x in ('', '.', '..') for x in name.split('/')):
        raise ValueError('write paths must be normalized relative paths')
    if any(not re.fullmatch(r'[A-Za-z0-9_.-]+', part) for part in name.split('/')):
        raise ValueError('invalid write path component')
    return tree, PurePosixPath(name)


def validate(inv):
    if not isinstance(inv, dict) or set(inv) != {'active', 'pending', 'completed', 'stop'}:
        raise ValueError('inventory must contain exactly active, pending, completed, stop')
    if type(inv['stop']) is not bool:
        raise ValueError('stop must be a boolean')
    if any(not isinstance(inv[k], list) or len(inv[k]) > 64 for k in ('active', 'pending', 'completed')):
        raise ValueError('inventory lists must each contain at most 64 entries')
    seen = set()
    for ident in inv['completed']:
        checked_id(ident)
        if ident in seen:
            raise ValueError('duplicate task ID')
        seen.add(ident)
    for task in inv['active'] + inv['pending']:
        if not isinstance(task, dict) or set(task) != FIELDS:
            raise ValueError('task fields mismatch')
        ident = checked_id(task['id'])
        if ident in seen:
            raise ValueError('duplicate task ID')
        seen.add(ident)
        if task['priority'] not in ('P1', 'P2', 'P3', 'P4'):
            raise ValueError('invalid priority')
        if type(task['phone_mutation']) is not bool or type(task['minutes']) is not int or not 1 <= task['minutes'] <= 240:
            raise ValueError('phone_mutation must be boolean and minutes between 1 and 240')
        for field in ('writes', 'depends_on'):
            if not isinstance(task[field], list) or len(task[field]) > 32:
                raise ValueError('task claims and dependencies must be bounded lists')
        for item in task['writes']:
            claim(item)
        for dep in task['depends_on']:
            checked_id(dep)
            if dep == ident:
                raise ValueError('task cannot depend on itself')
    if sum(t['phone_mutation'] for t in inv['active']) > 1:
        raise ValueError('conflicting active phone mutations require reconciliation')
    for i, task in enumerate(inv['active']):
        if any(overlaps(a, b) for other in inv['active'][i + 1:] for a in task['writes'] for b in other['writes']):
            raise ValueError('conflicting active writes require reconciliation')


def overlaps(left, right):
    lt, lp = claim(left)
    rt, rp = claim(right)
    return lt == rt and (lp == rp or lp in rp.parents or rp in lp.parents)


def schedule(inv, advice):
    validate(inv)
    try:
        rec = advice['recommendation']
        cap = rec['parallel_tasks_including_main']
        unknowns = rec['unknowns']
        if type(cap) is not int or not 1 <= cap <= 16 or not isinstance(unknowns, list) or any(not isinstance(x, str) for x in unknowns):
            raise ValueError('invalid resource advice')
    except (TypeError, KeyError, ValueError):
        cap, unknowns = 1, ['resource_advisory']
    unknowns = sorted(set(unknowns + ['model_quota', 'network', 'phone_state',
                                      'disk_io', 'gpu', 'context_usage']))
    active = list(inv['active'])
    admitted, deferred = [], {}
    completed = set(inv['completed'])
    pending = sorted(enumerate(inv['pending']), key=lambda pair: (pair[1]['priority'], pair[0]))
    for _, task in pending:
        ident, priority = task['id'], task['priority']
        if inv['stop']:
            reason = 'stop'
        elif priority == 'P4':
            reason = 'backlog'
        elif any(dep not in completed for dep in task['depends_on']):
            reason = 'dependency'
        elif task['phone_mutation'] and any(t['phone_mutation'] for t in active):
            reason = 'phone_busy'
        elif any(overlaps(a, b) for a in task['writes'] for other in active for b in other['writes']):
            reason = 'write_conflict'
        else:
            main_running = any(t['priority'] == 'P1' for t in active)
            reserved = 0 if main_running or priority == 'P1' else 1
            reason = 'capacity' if len(active) + reserved >= cap else None
        if reason:
            deferred[ident] = reason
        else:
            active.append(task)
            admitted.append(ident)
    # Recommendations only; the native owner must checkpoint and stop safely.
    excess = max(0, len(inv['active']) + (not any(t['priority'] == 'P1' for t in inv['active'])) - cap)
    pause = [t['id'] for t in inv['active'] if t['priority'] == 'P3'][:excess]
    return {'status': 'ADVISORY', 'capacity_including_main': cap, 'admitted': admitted,
            'deferred': deferred, 'pause_candidates': pause, 'unknowns': unknowns,
            'resource_source': advice.get('source', 'unknown') if isinstance(advice, dict) else 'unknown',
            'enforcement': 'cooperative; use native task control and agentctl device lock'}


def read_cached_advice(filename):
    """Trust only a fresh, private regular session sample; otherwise re-sample."""
    try:
        fd = os.open(filename, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
        with os.fdopen(fd, 'rb') as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_size > 65536:
                return None
            sample = json.load(handle)
        age = time.time() - sample['captured_at']
        if sample['version'] != 1 or not isinstance(age, (int, float)) or not -5 <= age <= 45:
            return None
        advice = sample['advice']
        rec = advice['recommendation']
        if type(rec['parallel_tasks_including_main']) is not int or not 1 <= rec['parallel_tasks_including_main'] <= 16 or not isinstance(rec['unknowns'], list) or any(not isinstance(x, str) for x in rec['unknowns']):
            return None
        return advice
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        return None


def local_advice():
    cached = read_cached_advice(os.environ.get('LS_RESOURCE_SNAPSHOT', ''))
    if cached is not None:
        return {**cached, 'source': 'session_monitor'}
    try:
        path = ROOT / '.agents/plugins/layer-sort-agent-kit/scripts/resource_snapshot.py'
        spec = importlib.util.spec_from_file_location('resource_snapshot', path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        observation = {'cpu': module.cpu_snapshot(), 'memory': module.memory_snapshot(),
                       'thermal': module.thermal_snapshot(), 'battery': module.battery_snapshot()}
        rec = module.recommend(observation)
        if observation['cpu'].get('one_minute_load_average') is None:
            rec['unknowns'].append('cpu_load')
        if observation['cpu'].get('available_logical_cpus') is None:
            rec['unknowns'].append('cpu_capacity')
        if observation['memory'].get('host_available_bytes') is None:
            rec['unknowns'].append('host_available_memory')
        return {'recommendation': rec, 'source': 'direct'}
    except Exception:
        return None


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('duplicate JSON key')
        result[key] = value
    return result


def decode_request(token):
    if not isinstance(token, str) or not TOKEN.fullmatch(token):
        raise ValueError('request must be 1-1400 unpadded base64url characters')
    try:
        raw = base64.b64decode(token + '=' * (-len(token) % 4), altchars=b'-_', validate=True)
        if base64.urlsafe_b64encode(raw).decode().rstrip('=') != token:
            raise ValueError('noncanonical base64url')
        return json.loads(raw.decode('utf-8'), object_pairs_hook=unique_object)
    except (binascii.Error, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError('invalid base64url JSON request') from error


def parse_tokens(tokens):
    if not tokens or sum(len(t) + 1 for t in tokens) > 1400 or len(tokens) > 256:
        raise ValueError('tokens exceed request bounds')
    if any(not re.fullmatch(r'[A-Za-z0-9_./-]+', t) for t in tokens):
        raise ValueError('invalid token characters')
    inv = {'active': [], 'pending': [], 'completed': [], 'stop': False}
    tasks = {}
    i = 0
    while i < len(tokens):
        op = tokens[i]
        count = {'active': 4, 'pending': 4, 'write': 3, 'depends': 2, 'done': 1, 'stop': 0}.get(op)
        if count is None or i + count >= len(tokens):
            raise ValueError('invalid or incomplete token record')
        args = tokens[i + 1:i + 1 + count]
        if op in ('active', 'pending'):
            ident, priority, phone, minutes = args
            if ident in tasks or phone not in ('yes', 'no') or not minutes.isascii() or not minutes.isdigit() or len(minutes) > 3:
                raise ValueError('invalid token task')
            task = {'id': ident, 'priority': priority, 'phone_mutation': phone == 'yes',
                    'writes': [], 'depends_on': [], 'minutes': int(minutes)}
            tasks[ident] = task
            inv[op].append(task)
        elif op in ('write', 'depends'):
            if args[0] not in tasks:
                raise ValueError('claim refers to an undeclared task')
            if op == 'write':
                tasks[args[0]]['writes'].append(args[1] + ':' + args[2])
            else:
                tasks[args[0]]['depends_on'].append(args[1])
        elif op == 'done':
            inv['completed'].append(args[0])
        else:
            if inv['stop']:
                raise ValueError('duplicate stop')
            inv['stop'] = True
        i += 1 + count
    validate(inv)
    return inv


def capability_notice(root):
    """Surface pending local CLI discoveries as unverified research input."""
    fd = None
    try:
        target = root / '.runtime/agent-evidence/capabilities.json'
        if target.resolve(strict=True) != target.absolute():
            return None
        fd = os.open(target, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_size > 131072:
            return None
        with os.fdopen(fd, 'rb') as stream:
            fd = None
            data = json.load(stream)
        if data.get('state') != 'PENDING_REVIEW':
            return None
        fingerprint, version = data.get('fingerprint'), data.get('version')
        if not isinstance(fingerprint, str) or not re.fullmatch(r'[0-9a-f]{64}', fingerprint):
            return None
        if not isinstance(version, str) or len(version) > 120:
            return None
        added, removed = data.get('added'), data.get('removed')
        if any(not isinstance(items, list) or len(items) > 256 or any(not isinstance(x, str) or not re.fullmatch(r'-{0,2}[a-z][a-z0-9-]{0,63}', x) for x in items) for items in (added, removed)):
            return None
        return {'state': 'PENDING_REVIEW', 'fingerprint': fingerprint, 'version': version,
                'added': added[:30], 'removed': removed[:30],
                'added_count': len(added), 'removed_count': len(removed), 'verified': False}
    except (OSError, ValueError, TypeError, AttributeError):
        return None
    finally:
        if fd is not None:
            os.close(fd)



def checkpoint_inventory(inventory):
    """Best effort only: failure must not alter the scheduling decision."""
    try:
        path = ROOT / 'tools/agents/task_checkpoint.py'
        spec = importlib.util.spec_from_file_location('task_checkpoint', path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.save_latest(ROOT, inventory)
        return {'status': 'SAVED', 'id': 'automatic', 'verification': 'UNVERIFIED_CLAIMS'}
    except Exception:
        return {'status': 'UNAVAILABLE', 'id': 'automatic', 'verification': 'UNVERIFIED_CLAIMS'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--request', help='unpadded base64url-encoded inventory JSON')
    group.add_argument('--tokens', nargs='+', help='plain token task inventory')
    args = parser.parse_args()
    try:
        inventory = decode_request(args.request) if args.request is not None else parse_tokens(args.tokens)
        result = schedule(inventory, local_advice())
        result['checkpoint'] = checkpoint_inventory(inventory)
        notice = capability_notice(ROOT)
        if notice is not None:
            result['capability_notice'] = notice
        print(json.dumps(result, sort_keys=True))
        return 0
    except ValueError as error:
        print(json.dumps({'status': 'FAIL', 'error': str(error)}))
        return 1


if __name__ == '__main__':
    sys.exit(main())
