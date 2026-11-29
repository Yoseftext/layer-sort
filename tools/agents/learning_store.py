#!/usr/bin/env python3
"""Local append-only observations; entries remain claims until reviewed."""
import argparse
import datetime
import fcntl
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


def record(root, task, category, status, evidence, note):
    if not ID.fullmatch(task) or category not in CATEGORIES or status not in ('PASS','FAIL','UNKNOWN'):
        raise ValueError('invalid task, category or status')
    if not EVIDENCE.fullmatch(evidence) or evidence.startswith('/') or any(x in ('', '.', '..') for x in evidence.split('/')) or not WORD.fullmatch(note):
        raise ValueError('invalid evidence or note')
    item = {'task': task, 'category': category, 'status': status, 'evidence_ref': evidence,
            'note': note, 'verification': 'UNVERIFIED_CLAIM',
            'timestamp': datetime.datetime.now(datetime.timezone.utc).isoformat()}
    data = (json.dumps(item, separators=(',', ':')) + '\n').encode()
    fd = _open_store(root)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if os.write(fd, data) != len(data):
            raise OSError('partial learning write')
    finally:
        os.close(fd)
    return item


def recent(root, category=None):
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
            return [json.loads(line) for line in lines[-50:]]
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
    put = sub.add_parser('record')
    for name in ('task', 'category', 'status', 'evidence', 'note'):
        put.add_argument(name)
    args = parser.parse_args()
    try:
        result = recent(ROOT, args.category) if args.action == 'recent' else record(ROOT, args.task, args.category, args.status, args.evidence, args.note)
        print(json.dumps(result, separators=(',', ':')))
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(json.dumps({'status':'FAIL','error':str(error)}))
        return 1
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
