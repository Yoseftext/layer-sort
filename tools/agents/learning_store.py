#!/usr/bin/env python3
"""Local append-only observations; entries remain claims until reviewed."""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat

ROOT = Path(__file__).resolve().parents[2]
ID = re.compile(r'[A-Z][A-Z0-9-]{2,63}\Z')
WORD = re.compile(r'[A-Za-z0-9_-]{1,120}\Z')
EVIDENCE = re.compile(r'[A-Za-z0-9_./-]{1,240}\Z')
CATEGORIES = ('agents', 'game', 'device', 'tooling')


def _open_store(root):
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    current = os.open(root, flags)
    try:
        for component in ('.runtime', 'agent-evidence'):
            try:
                os.mkdir(component, mode=0o700, dir_fd=current)
            except FileExistsError:
                pass
            next_fd = os.open(component, flags, dir_fd=current)
            os.close(current)
            current = next_fd
        fd = os.open('learning.jsonl', os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600, dir_fd=current)
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
            os.close(fd)
            raise ValueError('learning store must be a private owned regular file')
        return fd
    finally:
        os.close(current)



def evidence_digest(root, reference):
    """Hash a bounded in-project regular file; never follow symlinks or expose contents."""
    if not isinstance(reference, str) or not EVIDENCE.fullmatch(reference) or reference.startswith('/'):
        return None
    components = reference.split('/')
    if any(x in ('', '.', '..') or re.fullmatch(r'(?i)(?:\.git|\.ssh|\.env(?:\..*)?|secrets?|credentials?)', x) or
           re.search(r'(?i)\.(?:pem|key|keystore|jks)$', x) for x in components):
        return None
    directory = None
    fd = None
    try:
        flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        directory = os.open(root, flags)
        for component in components[:-1]:
            child = os.open(component, flags, dir_fd=directory)
            os.close(directory)
            directory = child
        fd = os.open(components[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size > 8 * 1024 * 1024:
            return None
        digest = hashlib.sha256()
        read_bytes = 0
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            read_bytes += len(chunk)
            if read_bytes > 8 * 1024 * 1024:
                return None
            digest.update(chunk)
        after = os.fstat(fd)
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (
                after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns):
            return None
        return digest.hexdigest()
    except OSError:
        return None
    finally:
        if fd is not None:
            os.close(fd)
        if directory is not None:
            os.close(directory)


def _find_task(fd, task):
    """Look up an ID while the caller holds the store lock."""
    item = None
    with os.fdopen(fd, 'rb', closefd=False) as store:
        while True:
            line = store.readline(65537)
            if not line:
                break
            if len(line) > 65536 or not line.endswith(b'\n'):
                raise ValueError('invalid learning entry')
            candidate = json.loads(line)
            if not isinstance(candidate, dict):
                raise ValueError('invalid learning entry')
            if candidate.get('task') == task:
                if item is not None:
                    raise ValueError('ambiguous task ID in learning history')
                item = candidate
    return item


def evidence_status(root, task):
    if not isinstance(task, str) or not ID.fullmatch(task):
        raise ValueError('invalid task ID')
    # Search the complete history so older duplicates cannot be hidden.
    fd = _open_store(root)
    try:
        fcntl.flock(fd, fcntl.LOCK_SH)
        item = _find_task(fd, task)
    finally:
        os.close(fd)
    if item is None:
        raise ValueError('task not found in learning history')
    baseline = item.get('evidence_sha256')
    if not isinstance(baseline, str) or not re.fullmatch(r'[0-9a-f]{64}', baseline):
        integrity = 'NO_BASELINE'
    else:
        current = evidence_digest(root, item.get('evidence_ref'))
        integrity = 'UNAVAILABLE' if current is None else ('UNCHANGED' if current == baseline else 'CHANGED')
    return {'task': task, 'category': item.get('category'), 'claimed_status': item.get('status'),
            'recorded_at': item.get('timestamp'), 'evidence_ref': item.get('evidence_ref'), 'integrity': integrity,
            'observation_note': item.get('note'),
            'verification': 'UNVERIFIED_CLAIM', 'note': 'Local baseline match only; independently review the evidence and claim.'}


def record(root, task, category, status, evidence, note):
    if not ID.fullmatch(task) or category not in CATEGORIES or status not in ('PASS','FAIL','UNKNOWN'):
        raise ValueError('invalid task, category or status')
    if not EVIDENCE.fullmatch(evidence) or evidence.startswith('/') or any(x in ('', '.', '..') for x in evidence.split('/')) or not WORD.fullmatch(note):
        raise ValueError('invalid evidence or note')
    item = {'task': task, 'category': category, 'status': status, 'evidence_ref': evidence,
            'note': note, 'verification': 'UNVERIFIED_CLAIM',
            'evidence_sha256': evidence_digest(root, evidence),
            'timestamp': datetime.datetime.now(datetime.timezone.utc).isoformat()}
    data = (json.dumps(item, separators=(',', ':')) + '\n').encode()
    fd = _open_store(root)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        previous = _find_task(fd, task)
        if previous is not None:
            # Require a real matching baseline before treating a retry as the
            # same observation. Older or missing evidence needs reconciliation.
            if (item['evidence_sha256'] is not None and
                    all(previous.get(key) == value for key, value in item.items()
                        if key != 'timestamp')):
                return previous
            raise ValueError('conflicting learning record for task ID; inspect the original evidence')
        if os.write(fd, data) != len(data):
            raise OSError('partial learning write')
    finally:
        os.close(fd)
    return item


def recent(root, category=None, *, full_window=False):
    if category is not None and category not in CATEGORIES:
        raise ValueError('invalid category')
    fd = _open_store(root)
    try:
        fcntl.flock(fd, fcntl.LOCK_SH)
        size = os.fstat(fd).st_size
        os.lseek(fd, max(0, size - 65536), os.SEEK_SET)
        content = os.read(fd, 65536)
        if size > 65536:
            content = content.partition(b'\n')[2]
        lines = content.splitlines()
        if category is None:
            return [json.loads(line) for line in (lines if full_window else lines[-50:])]
        items = [json.loads(line) for line in lines]
        if any(not isinstance(item, dict) for item in items):
            raise ValueError('invalid learning entry')
        return [item for item in items if item.get('category') == category][-50:]
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='action', required=True)
    get = sub.add_parser('recent')
    get.add_argument('category', nargs='?', choices=CATEGORIES)
    check = sub.add_parser('evidence')
    check.add_argument('task')
    put = sub.add_parser('record')
    for name in ('task', 'category', 'status', 'evidence', 'note'):
        put.add_argument(name)
    args = parser.parse_args()
    try:
        if args.action == 'recent':
            result = recent(ROOT, args.category)
        elif args.action == 'evidence':
            result = evidence_status(ROOT, args.task)
        else:
            result = record(ROOT, args.task, args.category, args.status, args.evidence, args.note)
        print(json.dumps(result, separators=(',', ':')))
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(json.dumps({'status':'FAIL','error':str(error)}))
        return 1
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
