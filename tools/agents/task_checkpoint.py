#!/usr/bin/env python3
"""Save scheduler context for manual recovery; never start or replay work."""
import argparse
import base64
import datetime
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location('schedule_tasks', Path(__file__).with_name('schedule_tasks.py'))
scheduler = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(scheduler)
NAME = re.compile(r'[A-Za-z0-9][A-Za-z0-9_-]{0,63}\Z')
HEAD = re.compile(r'[0-9a-f]{40}\Z')
TIMESTAMP = re.compile(r'\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)\Z')
MAX_BYTES = 65536


def git_head(root):
    result = subprocess.run(['git', '-C', str(root), 'rev-parse', '--verify', 'HEAD'],
                            capture_output=True, text=True, check=True, timeout=10)
    head = result.stdout.strip()
    if not HEAD.fullmatch(head):
        raise ValueError('invalid repository HEAD')
    return head



def worktree_state(root):
    """Inspect current Git changes only; this cannot establish prior side effects."""
    try:
        result = subprocess.run(
            ['git', '--no-optional-locks', '-c', 'core.fsmonitor=false', '-C', str(root),
             'status', '--porcelain=v1', '-z', '--untracked-files=normal', '--ignore-submodules=none'],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, timeout=10)
        return 'DIRTY' if result.stdout else 'CLEAN'
    except (OSError, subprocess.SubprocessError):
        return 'UNKNOWN'


def _directory(root):
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(root, flags)
    try:
        for component in ('.runtime', 'agent-evidence', 'checkpoints'):
            try:
                os.mkdir(component, mode=0o700, dir_fd=fd)
            except FileExistsError:
                pass
            child = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = child
            info = os.fstat(fd)
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
                raise ValueError('checkpoint directories must be owned and not group/world writable')
        return fd
    except Exception:
        os.close(fd)
        raise


def _name(name):
    if not isinstance(name, str) or not NAME.fullmatch(name):
        raise ValueError('invalid checkpoint ID')
    return name + '.json'


def save(root, name, inventory):
    filename = _name(name)
    scheduler.validate(inventory)
    data = {'version': 1, 'head': git_head(root), 'inventory': inventory,
            'captured_at': datetime.datetime.now(datetime.timezone.utc).isoformat()}
    encoded = (json.dumps(data, separators=(',', ':')) + '\n').encode()
    if len(encoded) > MAX_BYTES:
        raise ValueError('checkpoint too large')
    directory = _directory(root)
    try:
        fd = os.open(filename, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=directory)
        try:
            with os.fdopen(fd, 'wb') as handle:
                handle.write(encoded)
                handle.flush()
                os.fsync(handle.fileno())
        except Exception:
            os.unlink(filename, dir_fd=directory)
            raise
    finally:
        os.close(directory)
    return {'status': 'SAVED', 'checkpoint': name, 'verification': 'UNVERIFIED_CLAIMS'}



def save_latest(root, inventory):
    """Atomically publish one validated scheduler inventory; never waits for another writer."""
    scheduler.validate(inventory)
    directory = _directory(root)
    lock = None
    temporary = None
    try:
        lock = os.open('.latest.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600, dir_fd=directory)
        info = os.fstat(lock)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or
                info.st_mode & 0o077 or info.st_nlink != 1):
            raise ValueError('checkpoint lock must be a private owned regular file')
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        data = {'version': 1, 'head': git_head(root), 'inventory': inventory,
                'captured_at': datetime.datetime.now(datetime.timezone.utc).isoformat()}
        encoded = (json.dumps(data, separators=(',', ':')) + '\n').encode()
        if len(encoded) > MAX_BYTES:
            raise ValueError('checkpoint too large')
        temporary = '.latest-' + secrets.token_hex(16) + '.tmp'
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=directory)
        with os.fdopen(fd, 'wb') as handle:
            handle.write(encoded)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, '.automatic.json', src_dir_fd=directory, dst_dir_fd=directory)
        temporary = None
        os.fsync(directory)
    finally:
        if temporary is not None:
            try:
                os.unlink(temporary, dir_fd=directory)
            except FileNotFoundError:
                pass
        if lock is not None:
            os.close(lock)
        os.close(directory)


def _validate_captured_at(value):
    """Require an ISO-8601 UTC/offset timestamp matching checkpoint writer output."""
    if not isinstance(value, str) or len(value) > 64 or not TIMESTAMP.fullmatch(value):
        raise ValueError('invalid checkpoint captured_at')
    normalized = value[:-1] + '+00:00' if value.endswith('Z') else value
    try:
        parsed = datetime.datetime.fromisoformat(normalized)
    except ValueError as error:
        raise ValueError('invalid checkpoint captured_at') from error
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise ValueError('invalid checkpoint captured_at')
    return parsed


def inspect(root, name):
    return _inspect(root, _name(name), name)


def inspect_automatic(root):
    return _inspect(root, '.automatic.json', 'automatic')


def _inspect(root, filename, name):
    directory = _directory(root)
    try:
        fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=directory)
    finally:
        os.close(directory)
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or
                info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > MAX_BYTES):
            raise ValueError('checkpoint must be a private owned regular file')
        data = json.loads(handle.read(MAX_BYTES + 1), object_pairs_hook=scheduler.unique_object)
    if (not isinstance(data, dict) or set(data) != {'version', 'head', 'inventory', 'captured_at'} or
            type(data['version']) is not int or data['version'] != 1 or
            not isinstance(data['head'], str) or not HEAD.fullmatch(data['head'])):
        raise ValueError('invalid checkpoint')
    _validate_captured_at(data['captured_at'])
    scheduler.validate(data['inventory'])
    unresolved = [task['id'] for task in data['inventory']['active']]
    pending = [task['id'] for task in data['inventory']['pending']]
    head_matches = git_head(root) == data['head']
    current_worktree = worktree_state(root)
    return {'status': 'RECONCILIATION_REQUIRED' if unresolved or pending or not head_matches or current_worktree != 'CLEAN' else 'MANUAL_REVIEW',
            'checkpoint': name, 'captured_at': data['captured_at'], 'captured_head': data['head'],
            'head_matches': head_matches, 'worktree_state': current_worktree, 'worktree_state_source': 'git_status',
            'unresolved_active': unresolved, 'pending_state_uncertain': pending,
            'inventory': data['inventory'], 'execution': 'NONE', 'verification': 'UNVERIFIED_CLAIMS',
            'next_step': 'Inspect task state and side effects; prepare a fresh task only after reconciliation.'}


def reconcile(root, name, done, retry, blocked=None):
    """Build a stopped scheduler request from explicit, unverified operator decisions."""
    blocked = [] if blocked is None else blocked
    report = inspect_automatic(root) if name is None else inspect(root, name)
    if not report['head_matches'] or report['worktree_state'] != 'CLEAN':
        raise ValueError('reconciliation requires matching HEAD and a clean worktree')
    inv = report['inventory']
    tasks = inv['active'] + inv['pending']
    known = {t['id'] for t in tasks} | set(inv['completed'])
    if (len(done) != len(set(done)) or len(retry) != len(set(retry)) or
            len(blocked) != len(set(blocked)) or
            set(done) & set(retry) or set(done) & set(blocked) or set(retry) & set(blocked) or
            set(done) | set(retry) | set(blocked) != known or
            not set(retry) <= {t['id'] for t in tasks}):
        raise ValueError('classify each recorded task exactly once; completed-only records cannot be retried')
    fresh = {'active': [], 'pending': [t for t in tasks if t['id'] in retry],
             'completed': list(done), 'stop': True}
    scheduler.validate(fresh)
    request = base64.urlsafe_b64encode(json.dumps(fresh, separators=(',', ':')).encode()).decode().rstrip('=')
    if len(request) > 1400:
        raise ValueError('reconciled request exceeds scheduler limit')
    return {'status': 'PAUSED_RECONCILIATION', 'request': request, 'inventory': fresh,
            'blocked': list(blocked),
            'execution': 'NONE', 'verification': 'UNVERIFIED_OPERATOR_CLAIMS',
            'next_step': 'Review the request and independently verify side effects before explicitly removing stop.'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='action', required=True)
    put = sub.add_parser('save')
    put.add_argument('id')
    group = put.add_mutually_exclusive_group(required=True)
    group.add_argument('--tokens', nargs='+')
    group.add_argument('--request')
    get = sub.add_parser('inspect')
    get.add_argument('id')
    sub.add_parser('automatic')
    rec = sub.add_parser('reconcile')
    rec.add_argument('id', nargs='?')
    rec.add_argument('--automatic', action='store_true')
    rec.add_argument('--done', nargs='*', default=[])
    rec.add_argument('--retry', nargs='*', default=[])
    rec.add_argument('--blocked', nargs='*', default=[])
    args = parser.parse_args()
    try:
        if args.action == 'save':
            inv = scheduler.parse_tokens(args.tokens) if args.tokens is not None else scheduler.decode_request(args.request)
            result = save(ROOT, args.id, inv)
        elif args.action == 'inspect':
            result = inspect(ROOT, args.id)
        elif args.action == 'reconcile':
            if args.automatic == (args.id is not None):
                raise ValueError('choose a checkpoint ID or --automatic')
            result = reconcile(ROOT, None if args.automatic else args.id, args.done, args.retry, args.blocked)
        else:
            result = inspect_automatic(ROOT)
        print(json.dumps(result, sort_keys=True))
        return 0
    except (OSError, ValueError, json.JSONDecodeError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'FAIL', 'error': str(error)}))
        return 1


if __name__ == '__main__':
    sys.exit(main())
