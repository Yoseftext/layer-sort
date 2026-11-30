#!/usr/bin/env python3
"""Discover local CLI help changes; candidates are never automatically enabled."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
STORE = ROOT / '.runtime/agent-evidence'
CHILD = None


def reconcile(previous, fingerprint, version, help_text):
    if not re.fullmatch(r'[0-9a-f]{64}', fingerprint):
        raise ValueError('invalid CLI fingerprint')
    if previous and previous.get('fingerprint') == fingerprint:
        if previous.get('flags') or previous.get('commands'):
            return previous
        previous = None  # discard an incomplete observation for this CLI
    flags = sorted(set(re.findall(r'(?m)^\s{2,}(--[a-z][a-z0-9-]+)\b', help_text)))
    commands = sorted(set(re.findall(r'(?m)^\s{2}([a-z][a-z0-9-]+)\s{2,}', help_text)))
    if not flags and not commands:
        raise ValueError('CLI help contained no recognized capabilities')
    old = set((previous or {}).get('flags', []) + (previous or {}).get('commands', []))
    new = set(flags + commands)
    pending = previous if previous and previous.get('state') == 'PENDING_REVIEW' else {}
    # Reconstruct the last observed baseline, not a union of historical changes.
    # A later release may undo an addition or restore a removed capability.
    pending_added = set(pending.get('added', []))
    pending_removed = set(pending.get('removed', []))
    baseline = (old - (pending_added - pending_removed)) | (pending_removed - pending_added)
    added = new - baseline if previous else set()
    removed = baseline - new if previous else set()
    return {'schema':1,'fingerprint':fingerprint,'version':version.strip()[:120],
            'flags':flags,'commands':commands,'state':'PENDING_REVIEW' if previous else 'BASELINE',
            'added':sorted(added),'removed':sorted(removed),
            'verified':False,'note':'Help discovery only; review and locally verify before distribution.'}


def store_dir():
    for folder in (ROOT/'.runtime', STORE):
        folder.mkdir(mode=0o700, exist_ok=True)
        info=folder.lstat()
        if not stat.S_ISDIR(info.st_mode) or stat.S_ISLNK(info.st_mode) or info.st_uid != os.getuid():
            raise ValueError('unsafe capability directory')
    return STORE


def read_state(directory):
    file=directory/'capabilities.json'
    try:
        fd=os.open(file, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return None
    with os.fdopen(fd,'r',encoding='utf-8') as h:
        info=os.fstat(h.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_size>131072:
            raise ValueError('unsafe capability state')
        return json.load(h)


def probe_text(stdout, stderr, args):
    # Antigravity CLI writes --help to stderr on this platform.
    data = stdout + (b"\n" + stderr if args == ['--help'] else b"")
    return data.decode('utf-8')



def stop_child(child):
    """Stop and reap the local probe, including one that ignores SIGTERM."""
    if child.poll() is not None:
        return
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        child.wait(timeout=5)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait(timeout=5)


def capture(args, temporary):
    global CHILD
    node=shutil.which('node')
    if not node: raise ValueError('node unavailable')
    command=[node,str(ROOT/'tools/agent-guard/compatibility.mjs'),'--capture',str(ROOT),
             '--settings',str(temporary/'settings.json'),*args]
    CHILD=subprocess.Popen(command,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
    try:
        out, err=CHILD.communicate(timeout=25)
        if CHILD.returncode != 0 or len(out)>512000 or len(err)>512000: raise ValueError('read-only CLI probe failed')
        return probe_text(out, err, args)
    finally:
        try:
            stop_child(CHILD)
        finally:
            CHILD=None


def stop(_signal, _frame):
    if CHILD is not None and CHILD.poll() is None:
        try: os.killpg(CHILD.pid,signal.SIGTERM)
        except ProcessLookupError: pass
    raise SystemExit(143)


def scan(directory):
    cli=Path(os.environ.get('SAFE_AGY_SESSION_CLI',''))
    if not cli.is_absolute() or cli.name!='agy': raise ValueError('no pinned session CLI')
    temporary=cli.parent
    metadata=json.loads((temporary/'cli.json').read_text())
    if metadata.get('target') != str(cli): raise ValueError('invalid pinned CLI metadata')
    fingerprint=metadata.get('sha256','')
    previous=read_state(directory)
    if previous and previous.get('fingerprint') == fingerprint and (previous.get('flags') or previous.get('commands')) and previous.get('probe_evidence'):
        return previous
    version=capture(['--version'],temporary)
    help_text=capture(['--help'],temporary)
    if not version.strip(): raise ValueError('empty CLI version output')
    observed=reconcile(None,fingerprint,version,help_text)
    if previous and previous.get('fingerprint') == fingerprint and (previous.get('flags') or previous.get('commands')):
        if previous.get('flags') != observed['flags'] or previous.get('commands') != observed['commands']:
            raise ValueError('CLI help changed without a fingerprint change')
    result=reconcile(previous,fingerprint,version,help_text)
    result['version']=observed['version']
    result['probe_evidence']={'fingerprint':fingerprint,
        'version':{'status':'PASS','text_sha256':hashlib.sha256(version.encode('utf-8')).hexdigest()},
        'help':{'status':'PASS','text_sha256':hashlib.sha256(help_text.encode('utf-8')).hexdigest()},
        'scope':'Exit 0 and nonempty version / recognized help only; feature behavior unverified.',
        'handoff':['dependency-auditor','agent-platform','reviewer']}
    fd,tmp=tempfile.mkstemp(prefix='.capabilities-',dir=directory)
    try:
        os.fchmod(fd,0o600)
        with os.fdopen(fd,'w',encoding='utf-8') as h:json.dump(result,h,sort_keys=True)
        os.replace(tmp,directory/'capabilities.json')
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['scan','status']);args=parser.parse_args()
    signal.signal(signal.SIGTERM,stop)
    try:
        directory=store_dir()
        if args.action == 'status':
            # Atomic replace lets readers proceed while a new scan is running.
            result=read_state(directory)
        else:
            fd=os.open(directory/'capabilities.lock',os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW,0o600)
            try:
                fcntl.flock(fd,fcntl.LOCK_EX | fcntl.LOCK_NB)
                result=scan(directory)
            finally:os.close(fd)
        print(json.dumps(result or {'state':'UNKNOWN','verified':False},sort_keys=True))
        return 0
    except (OSError,ValueError,KeyError,json.JSONDecodeError,subprocess.SubprocessError) as e:
        print(json.dumps({'state':'UNKNOWN','verified':False,'error':str(e)}))
        return 1

if __name__=='__main__':raise SystemExit(main())
