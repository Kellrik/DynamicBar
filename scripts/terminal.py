#!/usr/bin/env python3
"""Read active iTerm2 TTY and its private zsh state; Read history only on explicit History panel requests; never read terminal output."""
import json, os, pathlib, re, shutil, subprocess, sys, time, signal, math, stat
ROOT = pathlib.Path.home() / '.config/btt/cache/terminal'

def run(args, timeout=2, cwd=None, env=None):
    try:
        return subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ''

def tty():
    return run(['/usr/bin/osascript','-e','tell application "iTerm2" to tell current session of current window to get tty'])

def state(t):
    if not re.fullmatch(r'/dev/ttys[0-9]+',t): return None
    try:
        state_path=ROOT / (pathlib.Path(t).name+'.state')
        info=state_path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_size>65536: return None
        fields=state_path.read_bytes().decode().split('\0')
        cwd,pid,running,cmd,start,code,elapsed,venv,conda,path,zsh,stamp=fields[:12]
        # Validate PID is alive and associated with this exact terminal.
        actual=run(['/bin/ps','-p',pid,'-o','tty='])
        if actual != pathlib.Path(t).name: return None
        if not pathlib.Path(cwd).is_dir(): return None
        return dict(tty=t,cwd=cwd,pid=int(pid),running=running=='1',command=cmd,started=float(start),exit=code,elapsed=float(elapsed or 0),venv=venv,conda=conda,path=path,zsh=zsh)
    except (OSError,ValueError,IndexError): return None

def git_environment():
    env=dict(os.environ, GIT_TERMINAL_PROMPT='0', GCM_INTERACTIVE='never', GIT_OPTIONAL_LOCKS='0', GIT_PAGER='cat')
    for key in ('GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE'):
        env.pop(key,None)
    return env

def git(cwd):
    def g(*args): return run(['/usr/bin/git','--no-optional-locks','-C',cwd,*args],timeout=1.5,env=git_environment())
    root=g('rev-parse','--show-toplevel')
    if not root: return {}
    raw=g('status','--porcelain=v2','--branch')
    result=dict(root=root,branch='',upstream='',ahead=0,behind=0,modified=0,added=0,deleted=0,untracked=0)
    for line in raw.splitlines():
        if line.startswith('# branch.head '): result['branch']=line[14:]
        elif line.startswith('# branch.upstream '): result['upstream']=line[18:]
        elif line.startswith('# branch.ab '):
            try: result['ahead'],result['behind']=map(abs,map(int,line[12:].split()))
            except ValueError: pass
        elif line.startswith('? '): result['untracked']+=1
        elif line.startswith(('1 ','2 ','u ')):
            xy=line.split()[1]
            for symbol,key in [('M','modified'),('A','added'),('D','deleted')]: result[key]+=int(symbol in xy)
    return result

def project(cwd,root):
    p=pathlib.Path(cwd)
    for folder in [p,*p.parents]:
        for filename,kind in [('platformio.ini','Embedded'),('Cargo.toml','Rust'),('pyproject.toml','Python'),('requirements.txt','Python'),('CMakeLists.txt','CMake'),('package.json','Node')]:
            if (folder/filename).is_file(): return kind,str(folder)
        if str(folder)==root or folder==pathlib.Path.home(): break
    return '',cwd

def command_processes(st):
    """Only descendants on the same TTY, created during this command."""
    import psutil
    if not st['running'] or st['started'] <= 0: return []
    shell=psutil.Process(st['pid'])
    if shell.terminal()!=st['tty']: return []
    rows=[]
    for p in shell.children(recursive=True):
        try:
            if p.terminal()==st['tty'] and p.create_time() >= st['started']-1 and p.status()!=psutil.STATUS_ZOMBIE:
                rows.append(p)
        except (psutil.NoSuchProcess, psutil.AccessDenied): pass
    return rows

def process_sample(st):
    import psutil
    children=command_processes(st)
    first={}
    for p in children:
        try: p.cpu_percent(None); first[p.pid]=p
        except (psutil.NoSuchProcess, psutil.AccessDenied): pass
    if first: time.sleep(.18)
    rows=[]
    for p in first.values():
        try:
            rows.append(dict(pid=p.pid, created=p.create_time(), name=p.name(), status=p.status(), cpu=p.cpu_percent(None), ram=round(p.memory_info().rss/1e6,1)))
        except (psutil.NoSuchProcess, psutil.AccessDenied): pass
    rows.sort(key=lambda p:(-p['cpu'],p['pid']))
    return rows

def process_signal(st, args):
    import psutil
    if len(args)!=5: return {'error':'Invalid process request'}
    op,pid,created,shell,started=args
    sig={'suspend':signal.SIGSTOP,'resume':signal.SIGCONT,'terminate':signal.SIGTERM}.get(op)
    if sig is None: return {'error':'Unknown signal'}
    try:
        created,started=float(created),float(started)
        if not math.isfinite(created) or not math.isfinite(started): return {'error':'Invalid process identity'}
        if not st['running'] or int(shell)!=st['pid'] or abs(started-st['started'])>0.001: return {'error':'Command changed'}
        target=next((p for p in command_processes(st) if p.pid==int(pid)),None)
        if target is None or abs(target.create_time()-created)>0.001: return {'error':'Process no longer matches'}
        # Recheck active TTY, shell and command immediately before signaling.
        current=tty(); latest=state(current)
        if current!=st['tty'] or not latest or not latest['running'] or latest['pid']!=st['pid'] or latest['started']!=st['started']: return {'error':'Session changed'}
        target=next((p for p in command_processes(latest) if p.pid==int(pid)),None)
        if target is None or abs(target.create_time()-created)>0.001: return {'error':'Process changed'}
        target.send_signal(sig)
        return {'success':True,'output':op.capitalize()+' signal sent'}
    except (ValueError, OSError, psutil.Error) as e: return {'error':str(e)}

# Project jobs: one per project, detached worker, private logs, no shell interpolation.
def project_actions(st, kind, folder):
    p=pathlib.Path(folder)
    candidates={
      'Python':[('Test',['python3','-m','pytest']),('Ruff',['ruff','check','.']),('Packages',['python3','-m','pip','list'])],
      'Rust':[('Check',['cargo','check']),('Build',['cargo','build']),('Run',['cargo','run']),('Test',['cargo','test']),('Clippy',['cargo','clippy'])],
      'CMake':[('Configure',['cmake','-S','.','-B','build']),('Build',['cmake','--build','build']),('Test',['ctest','--test-dir','build'])],
      'Embedded':[('Build',['pio','run']),('Upload',['pio','run','-t','upload'])],
      'Node':[(name.capitalize(),['npm','run',name]) for name in ('build','test','lint')],
    }.get(kind,[])
    if kind=='Python' and (p/'main.py').is_file(): candidates.insert(0,('Run',['python3','main.py']))
    if kind=='Node':
        try: scripts=json.loads((p/'package.json').read_text()).get('scripts',{})
        except (OSError,ValueError): scripts={}
        candidates=[(n,a) for n,a in candidates if a[-1] in scripts]
    return {n:[exe,*a[1:]] for n,a in candidates if (exe:=shutil.which(a[0],path=st['path']))}

def job_dir(folder):
    import hashlib
    base=ROOT/'jobs'; base.mkdir(mode=0o700,parents=True,exist_ok=True)
    d=base/hashlib.sha256(os.fsencode(folder)).hexdigest(); d.mkdir(mode=0o700,exist_ok=True)
    return d

def job_write(d, value):
    temp=d/('state.%d.tmp'%os.getpid()); temp.write_text(json.dumps(value)); os.chmod(temp,0o600); os.replace(temp,d/'state.json')

def job_read(d):
    try: return json.loads((d/'state.json').read_text())
    except (OSError,ValueError): return {}

def job_status(d):
    import psutil
    j=job_read(d)
    if j.get('status') in ('starting','running'):
        try:
            p=psutil.Process(j['worker']); alive=abs(p.create_time()-j['born'])<.01 and p.status()!=psutil.STATUS_ZOMBIE
        except (KeyError,psutil.Error): alive=False
        if not alive and time.time()-j.get('started',0)>30: j=dict(j,status='lost')
    return {k:v for k,v in j.items() if k in ('id','action','status','started','finished','exit')}

def project_request(st, op, args):
    import fcntl, uuid, psutil
    kind,folder=project(st['cwd'],git(st['cwd']).get('root',''))
    if not kind: return {'error':'No supported project'}
    d=job_dir(folder); actions=project_actions(st,kind,folder)
    if not args or args[0]!=folder: return {'error':'Project changed; reopen panel'}
    with open(d/'lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        j=job_status(d)
        if op=='project-start':
            if len(args)!=2 or args[1] not in actions: return {'error':'Action unavailable'}
            if j.get('status') in ('starting','running'): return {'error':'Project already running'}
            ident=uuid.uuid4().hex; name=args[1]
            request=dict(id=ident,action=name,argv=actions[name],cwd=folder,path=st['path'],venv=st['venv'],conda=st['conda'])
            req=d/(ident+'.json'); req.write_text(json.dumps(request)); os.chmod(req,0o600)
            job_write(d,dict(id=ident,action=name,status='starting',started=time.time()))
            try:
                worker=subprocess.Popen([sys.executable,os.path.abspath(__file__),'project-worker',str(d),ident],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
            except OSError as e:
                job_write(d,dict(id=ident,action=name,status='failed',started=time.time(),finished=time.time(),exit=1)); req.unlink(missing_ok=True); return {'error':str(e)}
            return {'output':'Started '+name}
        if len(args)!=2 or args[1]!=j.get('id'): return {'error':'Job changed'}
        if op=='project-cancel':
            if j.get('status') not in ('starting','running'): return {'error':'Job no longer running'}
            (d/(j['id']+'.cancel')).touch(mode=0o600); return {'output':'Cancellation requested'}
        if op=='project-log':
            try:
                with open(d/(j['id']+'.log'),'rb') as f:
                    f.seek(0,2); f.seek(max(0,f.tell()-24000)); data=f.read().decode('utf-8','replace')
                return {'output':data or 'No output yet'}
            except OSError: return {'output':'No output yet'}
    return {'error':'Unknown project action'}

def project_worker(d, ident):
    import psutil
    d=pathlib.Path(d); req=d/(ident+'.json'); r=json.loads(req.read_text()); req.unlink()
    j=dict(id=ident,action=r['action'],status='running',started=time.time(),worker=os.getpid(),born=psutil.Process().create_time())
    job_write(d,j); cancel=d/(ident+'.cancel'); env=dict(os.environ,PATH=r['path'],PYTHONUNBUFFERED='1',CI='1')
    for key in ('VIRTUAL_ENV','CONDA_PREFIX'):
        val=r['venv' if key=='VIRTUAL_ENV' else 'conda']
        if val: env[key]=val
        else: env.pop(key,None)
    code=1; cancelled=False
    try:
        with open(d/(ident+'.log'),'wb') as log:
            os.chmod(log.name,0o600)
            if cancel.exists(): cancelled=True
            else:
                p=subprocess.Popen(r['argv'],cwd=r['cwd'],env=env,stdin=subprocess.DEVNULL,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
                while p.poll() is None:
                    if cancel.exists():
                        cancelled=True
                        try: os.killpg(p.pid,signal.SIGTERM)
                        except ProcessLookupError: pass
                        try: p.wait(timeout=3)
                        except subprocess.TimeoutExpired:
                            try: os.killpg(p.pid,signal.SIGKILL)
                            except ProcessLookupError: pass
                        break
                    time.sleep(.2)
                code=p.wait()
    except OSError as e:
        with open(d/(ident+'.log'),'ab') as f: f.write(str(e).encode())
    finally:
        job_write(d,dict(j,status='cancelled' if cancelled else ('success' if code==0 else 'failed'),exit=code,finished=time.time())); cancel.unlink(missing_ok=True)


def history_rows(path):
    # Bounded tail read, no copies on disk. Skip multiline and control characters.
    with open(path, 'rb') as f:
        f.seek(0, os.SEEK_END); size=f.tell(); f.seek(max(0,size-512*1024))
        raw=f.read(512*1024).decode('utf-8',errors='replace')
        if size>512*1024: raw=raw.partition('\n')[2]
    rows=[]; seen=set(); continued=False
    for line in raw.split('\n'):
        if continued:
            continued=line.endswith('\\'); continue
        if line.endswith('\\'):
            continued=True; continue
        match=re.match(r'^: (\d+):(\d+);(.*)$',line)
        command=match[3] if match else line
        if not command.strip() or len(command)>2048 or any(ord(c)<32 or ord(c)==127 for c in command): continue
        # Best-effort exclusion of obvious credential commands; not a secret detector.
        if re.search(r'(?i)(gopass|password|passwd|token|secret|api[_-]?key|authorization|bearer|private[_-]?key)',command): continue
        rows.append(command)
    result=[]
    for command in reversed(rows):
        if command not in seen:
            result.append(command); seen.add(command)
        if len(result)>=100: break
    return result

def environment_rows(st):
    env=dict(os.environ, PATH=st['path'])
    if st['venv']: env['VIRTUAL_ENV']=st['venv']
    if st['conda']: env['CONDA_PREFIX']=st['conda']
    rows=[]
    for name in ('python3','pip3','rustc','cargo','clang','cmake','node','npm','git','pio'):
        exe=shutil.which(name,path=st['path'])
        if exe:
            version=run([exe,'--version'],timeout=1,cwd=st['cwd'],env=env).split('\n')[0][:180]
            rows.append({'name':name,'version':version or 'Version unavailable','path':exe})
    return rows

def nvim_state(t):
    if not re.fullmatch(r'/dev/ttys[0-9]+',t): return None
    folder=ROOT.parent/'nvim'; name=pathlib.Path(t).name
    for path in sorted(folder.glob(name+'-*.json'),key=lambda p:int(p.stem.rsplit('-',1)[-1]) if p.stem.rsplit('-',1)[-1].isdigit() else 0,reverse=True):
        try:
            info=path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_size>500000: continue
            d=json.loads(path.read_text()); pid=int(d['pid'])
            if path.name!=f'{name}-{pid}.json' or d['tty']!=name: continue
            anchor=int(d.get('anchor',pid))
            if anchor!=pid and run(['/bin/ps','-p',str(pid),'-o','ppid='])!=str(anchor): continue
            if run(['/bin/ps','-p',str(anchor),'-o','tty='])!=name: continue
            status=run(['/bin/ps','-p',str(anchor),'-o','state='])
            if not status or status.startswith(('T','Z')) or '+' not in status: continue
            sock=folder/f'{name}-{pid}.sock'
            info=sock.lstat()
            if d['socket']!=str(sock) or not stat.S_ISSOCK(info.st_mode) or info.st_uid!=os.getuid(): continue
            if type(d.get('buf')) is not int or d['buf']<=0: continue
            return d
        except (OSError,ValueError,KeyError,TypeError): continue
    return None

def nvim_action(args):
    expected,pid,buf,op,raw=args
    t=tty(); d=nvim_state(t)
    if t!=expected or not d or str(d['pid'])!=pid or str(d['buf'])!=buf: return {'error':'Editor session changed'}
    exe=d.get('exe','')
    if not isinstance(exe,str) or not os.path.isabs(exe): return {'error':'Neovim executable unavailable'}
    try:
        import psutil
    except ImportError:
        return {'error':'psutil is required for editor actions'}
    try:
        live=psutil.Process(int(pid))
        if live.uids().real!=os.getuid() or not os.path.samefile(exe,live.exe()):
            return {'error':'Neovim executable changed'}
    except (ImportError,OSError,ValueError,psutil.Error):
        return {'error':'Neovim executable unavailable'}
    try: payload=json.dumps({'buf':int(buf),'op':op,'arg':json.loads(raw)},ensure_ascii=True)
    except (ValueError,TypeError): return {'error':'Invalid editor request'}
    expr="v:lua.DynamicBarAction('"+payload.replace("'","''")+"')"
    try:
        r=subprocess.run([exe,'--server',d['socket'],'--remote-expr',expr],capture_output=True,text=True,timeout=4)
        msg=r.stdout.strip()
        return {'error':'' if r.returncode==0 and msg=='OK' else (msg[:180] or 'Editor did not respond')}
    except (OSError,subprocess.TimeoutExpired): return {'error':'Editor busy or unavailable'}

def snapshot(mode):
    t=tty(); s=state(t)
    if mode=='base':
        editor=nvim_state(t)
        if editor: return {'tty':t,'ready':True,'nvim':editor}
    if not s: return {'tty':t,'ready':False,'hookStatus':'Waiting for shell prompt' if t else 'No active iTerm2 session'}
    s['ready']=True
    # Only query Git when the visible panel actually uses it.
    if mode in ('base','git','directory','project'):
        s['git']=git(s['cwd'])
    if mode in ('base','project'):
        s['project'],s['projectRoot']=project(s['cwd'],s['git'].get('root',''))
    s['duration']=max(0,time.time()-s['started']) if s['running'] else s['elapsed']
    s['cpu']=None; s['ram']=None
    s['cpuCount']=os.cpu_count() or 1
    if mode=='project' and s['project']:
        s['projectActions']=list(project_actions(s,s['project'],s['projectRoot']))
        s['job']=job_status(job_dir(s['projectRoot']))
    if s['running'] and mode=='process':
        try:
            rows=process_sample(s)
            s['processes']=rows[:200]
            s['cpu']=round(sum(p['cpu'] for p in rows),1) if rows else None
            s['ram']=round(sum(p['ram'] for p in rows),1) if rows else None
        except Exception as e: s['processError']=type(e).__name__
    if mode=='tools':
        size=run(['/usr/bin/du','-sk',s['cwd']],timeout=2)
        try: s['size']=int(size.split()[0])*1024
        except (ValueError,IndexError): pass
    if mode=='environment':
        s['arch']=run(['/usr/bin/uname','-m']); s['languages']={}
        for name in ('python3',):
            executable=shutil.which(name,path=s['path'])
            if executable: s['languages'][name]=run([executable,'--version'],timeout=1).split('\n')[0][:100] or 'installed'
    if mode=='serial':
        try:
            from serial.tools import list_ports
            s['ports']=discover_serial_ports(list_ports)
        except ImportError: s['ports']=discover_serial_ports()
    # Never return PATH or shell arguments to the GUI.
    s.pop('path',None)
    return s

# Standalone Directory and Git requests. Never write Git commands into iTerm2.
def checked_git(root, args, timeout=5):
    env=git_environment()
    try:
        p=subprocess.run(['/usr/bin/git','-C',root,*args],env=env,capture_output=True,timeout=timeout)
        return p.returncode, p.stdout.decode('utf-8','replace'), p.stderr.decode('utf-8','replace')
    except (OSError,subprocess.TimeoutExpired) as e: return 1,'',str(e)

def workspace(args):
    operation,expected,cwd,*rest=args
    actual=tty(); st=state(actual)
    if actual!=expected or not st or st['cwd']!=cwd: return {'error':'Session or directory changed; reopen panel'}
    if operation=='history-list':
        try: return {'commands':history_rows(pathlib.Path.home()/'.zsh_history')}
        except OSError as e: return {'error':'History unavailable: '+str(e)}
    if operation=='environment-list': return {'rows':environment_rows(st)}
    if operation.startswith('project-'): return project_request(st,operation,rest)
    if operation=='process-signal':
        try: return process_signal(st,rest)
        except ImportError: return {'error':'psutil not installed'}
    if operation=='folders':
        path=pathlib.Path(rest[0])
        try:
            with os.scandir(path) as entries:
                rows=sorted(({'name':e.name,'path':e.path} for e in entries if e.is_dir() and not e.name.startswith('.')),key=lambda x:x['name'].casefold())
            return {'rows':rows[:1000],'path':str(path),'total':len(rows)}
        except OSError as e: return {'error':str(e)}
    if operation=='recent':
        executable=shutil.which('zoxide',path=st['path'])
        if not executable: return {'error':'zoxide not found'}
        paths=run([executable,'query','-l'],timeout=3).splitlines()
        return {'rows':[{'name':pathlib.Path(p).name or p,'path':p} for p in paths[:200] if pathlib.Path(p).is_dir()]}
    root=git(cwd).get('root')
    if not root: return {'error':'Not a Git repository'}
    if operation=='git-info':
        rc,out,err=checked_git(root,['status','--porcelain=v1','-z','--untracked-files=all'])
        if rc: return {'error':err or 'git status failed'}
        fields=out.split('\0'); rows=[]; i=0
        while i<len(fields) and fields[i]:
            x=fields[i]; i+=1
            if len(x)<4: continue
            xy=x[:2]; path=x[3:]; old=''
            if 'R' in xy or 'C' in xy:
                if i<len(fields): old=fields[i]; i+=1
            rows.append({'name':path,'path':path,'xy':xy,'old':old})
        rc,b,e=checked_git(root,['for-each-ref','--format=%(refname:short)','refs/heads'])
        if rc: return {'error':e or 'branch list failed'}
        rc,l,e=checked_git(root,['log','-30','--format=%h %s'])
        return {'root':root,'rows':rows[:1000],'total':len(rows),'branches':b.splitlines()[:500], 'logs':l.splitlines() if rc==0 else []}
    if not rest or rest[0]!=root: return {'error':'Repository changed; reopen Git'}
    rest=rest[1:]
    if operation=='diff' and len(rest)==1:
        code,out,err=checked_git(root,['--literal-pathspecs','diff','--no-ext-diff','--no-textconv','HEAD','--',rest[0]])
        if code and 'HEAD' in err: code,out,err=checked_git(root,['--literal-pathspecs','diff','--cached','--no-ext-diff','--no-textconv','--',rest[0]])
        return {'error':err or 'Diff failed'} if code else {'output':out[:100000] or 'No tracked diff (untracked or unchanged)'}
    if operation in ('stage','unstage','switch','fetch','pull','push'):
        if st['running']: return {'error':'Terminal busy; wait for prompt'}
        if operation in ('stage','unstage','switch') and len(rest)!=1: return {'error':'Missing argument'}
        if operation=='stage': cmd=['--literal-pathspecs','add','--',rest[0]]
        elif operation=='unstage': cmd=['--literal-pathspecs','restore','--staged','--',rest[0]]
        elif operation=='switch':
            rc,branches,_=checked_git(root,['for-each-ref','--format=%(refname:short)','refs/heads'])
            if rc or rest[0] not in branches.splitlines(): return {'error':'Branch no longer exists'}
            cmd=['switch','--',rest[0]]
        else: cmd={'fetch':['fetch'],'pull':['pull','--ff-only'],'push':['push']}[operation]
        active=tty()
        latest=state(active)
        if active!=actual or not latest or latest['cwd']!=cwd or latest['pid']!=st['pid'] or latest['running']:
            return {'error':'Session or prompt changed; reopen Git'}
        code,out,err=checked_git(root,cmd,timeout=30)
        return {'error':(err or out or 'Git failed')[:4000]} if code else {'output':(out+'\n'+err).strip()[:4000] or 'Success','success':True}
    return {'error':'Unknown operation'}


def discover_serial_ports(list_ports=None, device_dir='/dev'):
    """Merge pyserial metadata with actual callout device nodes (macOS fallback)."""
    found={}
    if list_ports is not None:
        try:
            for p in list_ports.comports():
                if p.device.startswith(('/dev/cu.', '/dev/ttyUSB', '/dev/ttyACM')):
                    found[p.device]={'path':p.device,'name':str(p.description or p.device)}
        except Exception:
            pass
    for pattern in ('cu.*','ttyUSB*','ttyACM*'):
        for node in pathlib.Path(device_dir).glob(pattern):
            if node.name in ('cu.Bluetooth-Incoming-Port','cu.debug-console'): continue
            found.setdefault(str(node),{'path':str(node),'name':node.name})
    return sorted(found.values(),key=lambda x:x['path'])

def serial_worker():
    """One serial connection per BTT process. EOF on stdin closes it."""
    import select
    try:
        import serial
        from serial.tools import list_ports
    except ImportError:
        for line in sys.stdin:
            print(json.dumps({'error':'pyserial missing in Dynamic Bar Python environment','ports':discover_serial_ports()}),flush=True)
        return
    port=None; rx=tx=0; buf=bytearray(); error=''; ports=[]; scanned=-1e9
    started=time.monotonic(); sample_time=started; last_rx=last_tx=0; rx_rate=tx_rate=0.0
    # Nonblocking pipe; avoid TextIO buffering hiding queued requests.
    fd=sys.stdin.fileno(); os.set_blocking(fd,False); pending=bytearray()
    def close():
        nonlocal port
        if port is not None:
            try: port.close()
            except Exception: pass
            port=None
    def scan():
        return discover_serial_ports(list_ports)
    def result():
        text=bytes(buf).decode('utf-8','replace')
        # Strip terminal control characters, including escape sequences' introducer.
        text=''.join(c if c in '\n\t' or c.isprintable() else ' ' for c in text)
        return dict(ports=ports,connected=port is not None,path=port.port if port else '',baud=port.baudrate if port else 0,rx=rx,tx=tx,rxRate=rx_rate,txRate=tx_rate,elapsed=max(0,time.monotonic()-started),text=text,hex=bytes(buf[-256:]).hex(' ').upper(),error=error)
    try:
        while True:
            if port:
                try:
                    data=port.read(min(65536,max(1,port.in_waiting)))
                    if data:
                        rx+=len(data); buf.extend(data); del buf[:-16384]
                except (OSError,serial.SerialException) as e:
                    error='Disconnected: '+str(e); close()
            now=time.monotonic()
            if now-sample_time>=1:
                dt=now-sample_time; rx_rate=(rx-last_rx)/dt; tx_rate=(tx-last_tx)/dt
                sample_time=now; last_rx=rx; last_tx=tx
            if not select.select([fd],[],[],0.04)[0]: continue
            chunk=os.read(fd,65536)
            if not chunk: break
            pending.extend(chunk)
            if len(pending)>65536: break
            while b'\n' in pending:
                line,_,rest=pending.partition(b'\n'); pending=bytearray(rest)
                try:
                    req=json.loads(line)
                    if not isinstance(req,dict): raise ValueError('Serial request must be a JSON object')
                    op=req.get('op')
                    if op=='status':
                        if now-scanned>2:
                            ports=scan(); scanned=now
                    elif op=='refresh':
                        ports=scan(); scanned=now; error='' if ports else 'No /dev/cu.* devices found'
                    elif op=='connect':
                        if port: raise ValueError('Disconnect current device first')
                        ports=scan(); path=req.get('path'); baud=req.get('baud')
                        if path not in [p['path'] for p in ports] or baud not in (1200,2400,4800,9600,19200,38400,57600,115200,230400,460800,921600): raise ValueError('Port or baud unavailable')
                        # Exclusive access where supported; avoid intentionally toggling DTR/RTS.
                        candidate=serial.Serial(port=None,baudrate=baud,timeout=0,write_timeout=0.25,exclusive=True)
                        candidate.dtr=False; candidate.rts=False; candidate.port=path
                        try: candidate.open()
                        except Exception:
                            candidate.close(); raise
                        port=candidate; rx=tx=last_rx=last_tx=0; rx_rate=tx_rate=0.0; buf.clear(); started=sample_time=time.monotonic(); error=''
                    elif op=='disconnect': close(); error=''; rx_rate=tx_rate=0.0
                    elif op=='clear': buf.clear(); error=''
                    elif op=='send':
                        if not port: raise ValueError('Not connected')
                        text=req.get('text')
                        if not isinstance(text,str): raise ValueError('Serial text must be a string')
                        data=text.encode('utf-8')
                        if not 0<len(data)<=1024: raise ValueError('Send must contain 1–1024 UTF-8 bytes')
                        tx+=port.write(data); error=''
                    else: raise ValueError('Unknown serial operation')
                except (ValueError,OSError,serial.SerialException,TypeError) as e: error=str(e)[:300]
                print(json.dumps(result(),ensure_ascii=True),flush=True)
    finally: close()

# Finder workspace: no shell interpolation, selection validated before every operation.
import hashlib, tempfile, zipfile, tarfile, gzip, urllib.parse

FINDER_JS = '''function run() { var f=Application('Finder'); var s=f.selection(); var w=f.windows(); var urls=s.map(function(x){return x.url()}); var cwd=''; if(w.length){try{cwd=w[0].target().url()}catch(e){}} else {cwd=f.desktop.url()} return JSON.stringify({urls:urls,cwd:cwd}); }'''

def finder_exec(argv, timeout=180):
    p=subprocess.run(argv,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout)
    if p.returncode: raise ValueError((p.stderr.decode(errors='replace').strip() or 'Command failed')[-350:])
    return p.stdout

def finder_tool(name):
    for folder in ('/opt/homebrew/bin','/usr/local/bin','/usr/bin','/bin'):
        p=pathlib.Path(folder)/name
        if p.is_file() and os.access(p,os.X_OK): return str(p)
    return None

def finder_url(s):
    u=urllib.parse.urlsplit(s or '')
    if u.scheme!='file' or u.netloc not in ('','localhost'): return ''
    return urllib.parse.unquote(u.path)

def finder_formats(p):
    ext=p.suffix.lower().lstrip('.')
    if not p.is_file() or p.is_symlink(): return []
    if ext in ('jpg','jpeg','png','tiff','tif','bmp','gif','heic','webp','pdf'):
        out=[] if ext=='pdf' else ['jpg','png','tiff','bmp','gif','heic']
        if ext=='pdf': out=['png','jpg'] # first page only, sips support varies
        if finder_tool('ffmpeg') and ext!='pdf': out+=['webp']
        if ext!='pdf' and finder_tool('magick'): out+=['pdf']
    elif ext in ('mp3','wav','flac','m4a','aac','ogg','aiff','opus'):
        out=['mp3','wav','flac','m4a','ogg','aac'] if finder_tool('ffmpeg') else []
    elif ext in ('mp4','mov','mkv','avi','webm','m4v'):
        out=['mp4','mov','mkv','webm','mp3','wav'] if finder_tool('ffmpeg') else []
    elif ext in ('txt','rtf','rtfd','html','htm','doc','docx','odt','webarchive'):
        out=['txt','rtf','html','docx','odt']
        if finder_tool('pandoc') and ext in ('txt','html','htm','docx','odt','rtf'): out+=['md']
        if finder_tool('soffice') or pathlib.Path('/Applications/LibreOffice.app/Contents/MacOS/soffice').is_file(): out+=['pdf']
    elif ext in ('md','markdown'):
        out=['html','docx','odt','rtf','txt'] if finder_tool('pandoc') else []
    else: out=[]
    canonical={'jpeg':'jpg','tif':'tiff','htm':'html','markdown':'md'}
    return [x for x in out if x!=canonical.get(ext,ext)]

def finder_snapshot():
    raw=json.loads(finder_exec(['/usr/bin/osascript','-l','JavaScript','-e',FINDER_JS],5))
    paths=sorted(set(filter(None,map(finder_url,raw['urls'])))); cwd=finder_url(raw['cwd'])
    if len(paths)>100: raise ValueError('Select at most 100 items')
    rows=[]; formats=None
    for s in paths:
        p=pathlib.Path(s); st=p.lstat(); fm=set(finder_formats(p)); formats=fm if formats is None else formats&fm
        rows.append(dict(path=s,name=p.name,size=st.st_size if p.is_file() else 0,kind='Link' if p.is_symlink() else 'Folder' if p.is_dir() else p.suffix.upper().lstrip('.') or 'File',mode=oct(stat.S_IMODE(st.st_mode)),identity=[st.st_dev,st.st_ino,st.st_mtime_ns,st.st_size]))
    token=hashlib.sha256(json.dumps([cwd,[(r['path'],r['identity']) for r in rows]],ensure_ascii=True).encode()).hexdigest()
    return dict(cwd=cwd,rows=rows,formats=sorted(formats or []),token=token,tools={k:bool(finder_tool(k)) for k in ('ffmpeg','pandoc','magick','soffice','nvim','code','codex')})

def finder_unique(p):
    for i in range(10000):
        q=p if i==0 else p.with_name(f'{p.stem} ({i}){p.suffix}')
        if not os.path.lexists(q): return q
    raise ValueError('No free output name')

def finder_publish(tmp,dst):
    # Atomic exclusive publication of a regular file; never replace an existing destination.
    os.link(tmp,dst)

def finder_convert(p,fmt):
    if fmt not in finder_formats(p): raise ValueError('Format unavailable for '+p.name)
    dst=finder_unique(p.with_suffix('.'+fmt)); ext=p.suffix.lower().lstrip('.')
    with tempfile.TemporaryDirectory(prefix='.dynamicbar-',dir=p.parent) as d:
        out=pathlib.Path(d)/('output.'+fmt)
        if ext in ('jpg','jpeg','png','tiff','tif','bmp','gif','heic','webp','pdf'):
            if fmt=='pdf': argv=[finder_tool('magick'),str(p),str(out)]
            elif fmt=='webp' or (ext=='webp' and finder_tool('ffmpeg')): argv=[finder_tool('ffmpeg'),'-nostdin','-v','error','-i',str(p),'-frames:v','1',str(out)]
            else: argv=['/usr/bin/sips','-s','format',{'jpg':'jpeg'}.get(fmt,fmt),str(p),'--out',str(out)]
        elif ext in ('mp3','wav','flac','m4a','aac','ogg','aiff','opus','mp4','mov','mkv','avi','webm','m4v'):
            argv=[finder_tool('ffmpeg'),'-nostdin','-v','error','-i',str(p)] + (['-vn'] if fmt in ('mp3','wav','flac','m4a','ogg','aac') else [])+[str(out)]
        elif fmt=='pdf':
            office=finder_tool('soffice') or '/Applications/LibreOffice.app/Contents/MacOS/soffice'
            profile=pathlib.Path(d)/'profile'; argv=[office,'-env:UserInstallation='+profile.as_uri(),'--headless','--convert-to','pdf','--outdir',d,str(p)]; out=pathlib.Path(d)/(p.stem+'.pdf')
        elif ext in ('md','markdown') or fmt=='md':
            argv=[finder_tool('pandoc'),str(p),'-o',str(out)] if fmt!='txt' else [finder_tool('pandoc'),str(p),'-t','plain','-o',str(out)]
        else: argv=['/usr/bin/textutil','-noload','-nostore','-convert',fmt,'-output',str(out),str(p)]
        if argv: finder_exec(argv)
        if not out.is_file() or out.stat().st_size==0: raise ValueError('Converter produced no output')
        finder_publish(out,dst)
    return dst

def finder_archive(paths,fmt):
    if fmt not in ('zip','tar','tar.gz','gz'): raise ValueError('Invalid archive format')
    if any(p.is_symlink() for p in paths): raise ValueError('Symbolic links are not supported in archives')
    if len({p.name.casefold() for p in paths})!=len(paths) or any(a in b.parents for a in paths for b in paths if a!=b): raise ValueError('Archive selection contains duplicate names or nested items')
    if fmt=='gz' and (len(paths)!=1 or not paths[0].is_file()): raise ValueError('GZIP requires one regular file')
    parent=paths[0].parent; dst=finder_unique(parent/((paths[0].name if len(paths)==1 else 'Archive')+'.'+fmt))
    with tempfile.TemporaryDirectory(prefix='.dynamicbar-',dir=parent) as d:
        out=pathlib.Path(d)/'archive'
        def entries(p):
            yield p
            if p.is_dir():
                for x in p.rglob('*'): yield x
        if fmt=='gz':
            with paths[0].open('rb') as src, gzip.open(out,'wb') as dstfile: shutil.copyfileobj(src,dstfile)
        elif fmt=='zip':
            with zipfile.ZipFile(out,'w',zipfile.ZIP_DEFLATED) as z:
                for p in paths:
                    for x in entries(p):
                        if x.is_symlink() or not (x.is_file() or x.is_dir()): raise ValueError('Unsupported archive member: '+x.name)
                        z.write(x,p.name+('/'+str(x.relative_to(p)) if x!=p else ''))
        else:
            with tarfile.open(out,'w:gz' if fmt=='tar.gz' else 'w') as t:
                for p in paths:
                    for x in entries(p):
                        if x.is_symlink() or not (x.is_file() or x.is_dir()): raise ValueError('Unsupported archive member: '+x.name)
                        t.add(x,arcname=p.name+('/'+str(x.relative_to(p)) if x!=p else ''),recursive=False)
        finder_publish(out,dst)
    return dst

def exclusive_rename(src,dst):
    import ctypes
    rename=ctypes.CDLL(None,use_errno=True).renamex_np
    rename.argtypes=[ctypes.c_char_p,ctypes.c_char_p,ctypes.c_uint]
    rename.restype=ctypes.c_int
    if rename(os.fsencode(src),os.fsencode(dst),4)!=0:  # RENAME_EXCL
        err=ctypes.get_errno()
        raise OSError(err,os.strerror(err),str(dst))

def finder_extract(p):
    if p.is_symlink() or not p.is_file(): raise ValueError('Select a regular archive file')
    if p.suffix.lower()=='.gz' and not tarfile.is_tarfile(p):
        dst=finder_unique(p.with_suffix(''))
        with tempfile.TemporaryDirectory(prefix='.dynamicbar-',dir=p.parent) as d:
            out=pathlib.Path(d)/'output'; total=0
            with gzip.open(p,'rb') as src,out.open('wb') as f:
                for block in iter(lambda:src.read(1024*1024),b''):
                    total+=len(block)
                    if total>5*1024**3: raise ValueError('GZIP exceeds 5 GiB safety limit')
                    f.write(block)
            finder_publish(out,dst)
        return dst
    dst=finder_unique(p.parent/(p.name.removesuffix('.tar.gz') if p.name.endswith('.tar.gz') else p.stem))
    with tempfile.TemporaryDirectory(prefix='.dynamicbar-',dir=p.parent) as d:
        root=pathlib.Path(d)/'contents'; root.mkdir(); count=0; total=0
        def target(name,size):
            nonlocal count,total
            count+=1; total+=size
            if count>20000 or total>5*1024**3: raise ValueError('Archive exceeds safety limit (20k entries / 5 GiB)')
            q=pathlib.PurePosixPath(name)
            if q.is_absolute() or '..' in q.parts or '\\' in name: raise ValueError('Unsafe archive path')
            return root.joinpath(*q.parts)
        def write(q,src):
            q.parent.mkdir(parents=True,exist_ok=True)
            with q.open('xb') as out: shutil.copyfileobj(src,out)
        if zipfile.is_zipfile(p):
            with zipfile.ZipFile(p) as z:
                for m in z.infolist():
                    q=target(m.filename,m.file_size)
                    if stat.S_ISLNK(m.external_attr>>16): raise ValueError('Archive contains symbolic link')
                    if m.is_dir(): q.mkdir(parents=True,exist_ok=True)
                    else:
                        with z.open(m) as src: write(q,src)
        elif tarfile.is_tarfile(p):
            with tarfile.open(p) as t:
                for m in t:
                    q=target(m.name,m.size)
                    if m.isdir(): q.mkdir(parents=True,exist_ok=True)
                    elif m.isfile():
                        with t.extractfile(m) as src: write(q,src)
                    else: raise ValueError('Archive contains links or special files')
        else: raise ValueError('Only ZIP, TAR and compressed TAR archives supported')
        # Publish the completed directory as one operation without replacing a destination.
        exclusive_rename(root,dst)
    return dst

def finder_action(op,token,arg):
    snap=finder_snapshot()
    if snap['token']!=token: raise ValueError('Finder selection changed; choose action again')
    paths=[pathlib.Path(r['path']) for r in snap['rows']]; cwd=pathlib.Path(snap['cwd']) if snap['cwd'] else None
    if op=='navigate':
        dest={'Home':pathlib.Path.home(),'Desktop':pathlib.Path.home()/'Desktop','Downloads':pathlib.Path.home()/'Downloads','Documents':pathlib.Path.home()/'Documents','Parent':cwd.parent if cwd else None}.get(arg)
        if dest is None or not dest.is_dir(): raise ValueError('Folder unavailable')
        finder_exec(['/usr/bin/open',str(dest)],10); return {'message':'Opened '+dest.name}
    if op=='hidden':
        finder_exec(['/usr/bin/osascript','-e','tell application "System Events"\n if name of first application process whose frontmost is true is not "Finder" then error "Finder is not active"\n keystroke "." using {command down, shift down}\nend tell'],10); return {'message':'Hidden files toggled'}
    if op=='open':
        folder=paths[0] if len(paths)==1 and paths[0].is_dir() else cwd
        if folder is None or not folder.is_dir(): raise ValueError('No folder')
        if arg=='Finder': finder_exec(['/usr/bin/open',str(folder)],10)
        elif arg=='VS Code':
            code=finder_tool('code'); finder_exec([code,str(folder)] if code else ['/usr/bin/open','-a','Visual Studio Code',str(folder)],10)
        elif arg in ('iTerm2','Neovim','Codex'):
            import shlex
            cmd='cd -- '+shlex.quote(str(folder))
            if arg!='iTerm2':
                exe=finder_tool('nvim' if arg=='Neovim' else 'codex')
                if not exe: raise ValueError(arg+' executable not found')
                cmd+=' && '+shlex.quote(exe)+(' '+shlex.quote(str(paths[0])) if arg=='Neovim' and len(paths)==1 and paths[0].is_file() else '')
            script='on run argv\n tell application "iTerm2"\n activate\n set w to (create window with default profile)\n tell current session of w to write text (item 1 of argv)\n end tell\nend run'
            finder_exec(['/usr/bin/osascript','-e',script,cmd],10)
        else: raise ValueError('Unknown application')
        return {'message':'Opened '+arg}
    if op=='path':
        values=paths or ([cwd] if cwd else [])
        if not values: raise ValueError('No path')
        text='\n'.join(os.path.relpath(p,cwd) if arg=='Relative' and cwd else str(p) for p in values)
        subprocess.run(['/usr/bin/pbcopy'],input=text.encode(),check=True,timeout=5); return {'message':'Path copied'}
    if not paths: raise ValueError('Select files in Finder')
    if op=='convert':
        outputs=[]
        for p in paths:
            try: outputs.append(str(finder_convert(p,arg)))
            except Exception as e: return {'error':str(e),'outputs':outputs}
        return {'message':f'Converted {len(outputs)} file(s)','outputs':outputs}
    if op=='archive': return {'message':'Archive created','outputs':[str(finder_archive(paths,arg))]}
    if op=='extract':
        outputs=[]
        for p in paths:
            try: outputs.append(str(finder_extract(p)))
            except Exception as e: return {'error':str(e),'outputs':outputs}
        return {'message':'Extracted','outputs':outputs}
    if op=='checksum':
        if arg not in ('sha256','md5'): raise ValueError('Unknown hash')
        hashes=[]
        for p in paths:
            if not p.is_file() or p.is_symlink(): raise ValueError('Select regular files')
            h=hashlib.new(arg)
            with p.open('rb') as f:
                for block in iter(lambda:f.read(1024*1024),b''): h.update(block)
            hashes.append(h.hexdigest()+'  '+p.name)
        subprocess.run(['/usr/bin/pbcopy'],input='\n'.join(hashes).encode(),check=True,timeout=5)
        return {'message':'Hashes copied'+(' · identical' if len(hashes)>1 and len(set(x.split()[0] for x in hashes))==1 else ''),'outputs':hashes}
    if op=='info':
        count=total=0; start=time.monotonic()
        for p in paths:
            for x in (p.rglob('*') if p.is_dir() and not p.is_symlink() else [p]):
                if time.monotonic()-start>20: raise ValueError('Size scan exceeded 20 seconds')
                if x.is_file() and not x.is_symlink(): count+=1; total+=x.stat().st_size
        return {'message':f'{count} files · {total/1024**2:.2f} MiB','outputs':[r['name']+' · '+r['kind']+' · '+r['mode'] for r in snap['rows']]}
    if op=='permission':
        if arg not in ('Exec +','Exec -','Write +','Write -'): raise ValueError('Invalid permission')
        if any(p.is_symlink() or not p.is_file() for p in paths): raise ValueError('Select regular files only')
        bit=stat.S_IXUSR if arg.startswith('Exec') else stat.S_IWUSR
        for p in paths:
            mode=stat.S_IMODE(p.stat().st_mode); p.chmod(mode|bit if arg.endswith('+') else mode&~bit)
        return {'message':'Owner permission updated'}
    if op=='rename':
        if arg not in ('Number','Lowercase','Uppercase','Prefix','Suffix','Replace'): raise ValueError('Unknown rename mode')
        text=''
        if arg in ('Prefix','Suffix','Replace'):
            prompt='Enter old=>new (for example draft=>final)' if arg=='Replace' else 'Enter '+arg.lower()+' text'
            script='on run argv\n text returned of (display dialog (item 1 of argv) default answer "" with title "Dynamic Bar Rename" buttons {"Cancel", "Continue"} default button "Continue" cancel button "Cancel")\nend run'
            text=finder_exec(['/usr/bin/osascript','-e',script,prompt],120).decode('utf-8').rstrip('\n')
            if not text or len(text)>160 or any(ord(c)<32 or c in '/\\' for c in text): raise ValueError('Enter safe filename text')
        plan=[]
        for i,p in enumerate(paths,1):
            stem=p.stem if not p.is_dir() else p.name; suffix=p.suffix if not p.is_dir() else ''
            name={'Number':f'{i:03d}_{stem}','Lowercase':stem.lower(),'Uppercase':stem.upper(),'Prefix':text+stem,'Suffix':stem+text}.get(arg)
            if arg=='Replace':
                if '=>' not in text: raise ValueError('Syntax: old=>new')
                a,b=text.split('=>',1)
                if not a: raise ValueError('Empty search text')
                name=stem.replace(a,b)
            if not name or name in ('.','..'): raise ValueError('Invalid resulting name')
            q=p.with_name(name+suffix)
            if q!=p: plan.append((p,q))
        if len({str(q).casefold() for p,q in plan})!=len(plan) or any(os.path.lexists(q) for p,q in plan): raise ValueError('Rename would collide with existing name (case-only changes may be blocked)')
        if not plan: return {'message':'No changes needed'}
        preview='\n'.join(p.name+' → '+q.name for p,q in plan[:8]) + ('\n…and '+str(len(plan)-8)+' more' if len(plan)>8 else '')
        script='on run argv\n display dialog (item 1 of argv) with title "Confirm Rename" buttons {"Cancel","Rename"} default button "Cancel" cancel button "Cancel"\nend run'
        finder_exec(['/usr/bin/osascript','-e',script,preview],120)
        if finder_snapshot()['token']!=token: raise ValueError('Selection changed; rename cancelled')
        done=[]
        for p,q in plan:
            try: exclusive_rename(p,q)
            except OSError as e: return {'error':'Rename failed: '+str(e),'outputs':done}
            done.append(str(q))
        return {'message':f'Renamed {len(done)} item(s)','outputs':done}
    raise ValueError('Unknown Finder operation')

def finder_dispatch(args):
    try:
        return finder_snapshot() if not args else finder_action(*args)
    except Exception as e: return {'error':str(e)[:500]}


# Global System Tools: explicit, bounded requests only. No background service.
import plistlib, socket

def sys_command(argv, timeout=6):
    env=dict(os.environ, HOMEBREW_NO_AUTO_UPDATE='1', HOMEBREW_NO_ANALYTICS='1', HOMEBREW_NO_COLOR='1', LC_ALL='C')
    p=subprocess.run(argv,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout,env=env)
    if p.returncode: raise ValueError((p.stderr.decode(errors='replace').strip() or f'Exit {p.returncode}')[-300:])
    return p.stdout

def sys_text(argv,timeout=6): return sys_command(argv,timeout).decode(errors='replace').strip()

def sys_optional(argv,timeout=4):
    try: return sys_text(argv,timeout)
    except (OSError,ValueError,subprocess.TimeoutExpired): return ''

def system_wifi():
    ports=sys_text(['/usr/sbin/networksetup','-listallhardwareports'])
    for block in re.split(r'\n\s*\n',ports):
        if re.search(r'^Hardware Port: (?:Wi-Fi|AirPort)$',block,re.M):
            m=re.search(r'^Device: (en\d+)$',block,re.M)
            if m: return m.group(1)
    return ''

def system_network():
    route=sys_optional(['/sbin/route','-n','get','default'])
    def field(name):
        m=re.search(r'^\s*'+name+r':\s*(\S+)',route,re.M); return m.group(1) if m else ''
    iface=field('interface'); gateway=field('gateway')
    ip=sys_optional(['/usr/sbin/ipconfig','getifaddr',iface]) if re.fullmatch(r'[a-zA-Z0-9]+',iface) else ''
    if iface and not ip and re.fullmatch(r'[a-zA-Z0-9]+',iface):
        config=sys_optional(['/sbin/ifconfig',iface]); m=re.search(r'\binet (\d+\.\d+\.\d+\.\d+)',config); ip=m.group(1) if m else ''
    dns=sys_optional(['/usr/sbin/scutil','--dns'])
    dns=list(dict.fromkeys(re.findall(r'^\s*nameserver\[\d+\]\s*:\s*(\S+)',dns,re.M)))[:20]
    try: wifi=system_wifi()
    except (OSError,ValueError,subprocess.TimeoutExpired): wifi=''
    power=sys_optional(['/usr/sbin/networksetup','-getairportpower',wifi]) if wifi else ''
    state='On' if power.endswith(': On') else 'Off' if power.endswith(': Off') else 'Unknown'
    return dict(interface=iface,ip=ip,gateway=gateway,dns=dns,wifi=wifi,wifiState=state)

def system_battery():
    text=sys_optional(['/usr/bin/pmset','-g','batt'])
    m=re.search(r'(\d+)%',text)
    result={'percent':int(m.group(1)) if m else None,'source':'AC' if 'AC Power' in text else 'Battery' if 'Battery Power' in text else 'Unknown'}
    r=re.search(r'\d+%;\s*([^;\n]+)',text); result['state']=r.group(1).strip() if r else 'Unknown'
    r=re.search(r'(\d+:\d+) remaining',text); result['remaining']=r.group(1) if r else ''
    try:
        rows=plistlib.loads(sys_command(['/usr/sbin/ioreg','-a','-r','-c','AppleSmartBattery'],4)); b=rows[0] if rows else {}
        cycles=b.get('CycleCount'); maxc=b.get('AppleRawMaxCapacity'); design=b.get('DesignCapacity')
        if isinstance(cycles,int): result['cycles']=cycles
        if isinstance(maxc,(int,float)) and isinstance(design,(int,float)) and design>0 and 0<maxc/design<=1.3: result['capacityEstimate']=round(100*maxc/design,1)
        a=b.get('InstantAmperage',b.get('Amperage')); v=b.get('Voltage')
        if isinstance(a,int) and a>=2**63: a-=2**64
        elif isinstance(a,int) and 2**31<=a<2**32: a-=2**32
        if isinstance(a,(int,float)) and isinstance(v,(int,float)) and 0<v<30000 and abs(a)<30000: result['watts']=round(a*v/1e6,2)
    except (OSError,ValueError,subprocess.TimeoutExpired,plistlib.InvalidFileException,IndexError,TypeError): pass
    return result

def system_disks():
    text=sys_text(['/bin/df','-kP'],6); rows=[]
    for line in text.splitlines()[1:]:
        cols=line.split(None,5)
        if len(cols)!=6: continue
        dev,total,used,avail,pct,mount=cols
        if mount not in ('/','/System/Volumes/Data') and not mount.startswith('/Volumes/'): continue
        try: rows.append(dict(name='Startup Data' if mount=='/System/Volumes/Data' else 'Macintosh HD' if mount=='/' else pathlib.Path(mount).name,mount=mount,device=dev,total=int(total)*1024,used=int(used)*1024,free=int(avail)*1024))
        except ValueError: continue
    if any(x['mount']=='/System/Volumes/Data' for x in rows): rows=[x for x in rows if x['mount']!='/']
    return rows

def system_services():
    brew=finder_tool('brew')
    if not brew: raise ValueError('Homebrew not installed')
    rows=json.loads(sys_command([brew,'services','list','--json'],15))
    if not isinstance(rows,list): raise ValueError('Unexpected Homebrew response')
    return [{'name':x['name'],'status':str(x.get('status','unknown')),'user':str(x.get('user') or '')} for x in rows if isinstance(x,dict) and isinstance(x.get('name'),str) and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.@+/-]{0,150}',x['name'])]

def system_brightness():
    tool=finder_tool('brightness')
    if not tool: return {'available':False,'rows':[]}
    raw=sys_text([tool,'-l'],4); rows={}
    for line in raw.splitlines():
        m=re.search(r'^display (\d+): .*\bID (0x[0-9a-fA-F]+)',line)
        if m: rows[m.group(1)]={'id':m.group(2).lower(),'builtin':'built-in' in line}
        m=re.search(r'^display (\d+): brightness ([0-9.]+)',line)
        if m and m.group(1) in rows:
            val=float(m.group(2))
            if 0<=val<=1: rows[m.group(1)]['percent']=round(val*100)
    return {'available':True,'rows':[x for x in rows.values() if 'percent' in x]}

def system_dispatch(args):
    try:
        op=args[0] if args else ''
        rest=args[1:]
        if op=='network' and not rest: return system_network()
        if op=='wifi' and len(rest)==2:
            iface,wanted=rest
            if wanted not in ('On','Off') or not re.fullmatch(r'en\d+',iface) or iface!=system_wifi(): raise ValueError('Wi-Fi interface changed')
            sys_text(['/usr/sbin/networksetup','-setairportpower',iface,wanted.lower()],8)
            data=system_network(); data['message']='Wi-Fi '+data['wifiState']; return data
        if op=='net-test' and not rest:
            start=time.monotonic()
            try:
                with socket.create_connection(('1.1.1.1',443),timeout=3): pass
                return {'message':f'TCP 1.1.1.1:443 · {round((time.monotonic()-start)*1000)} ms'}
            except OSError: return {'error':'TCP test failed · 1.1.1.1:443'}
        if op=='power' and not rest: return system_battery()
        if op=='storage' and not rest: return {'rows':system_disks()}
        if op=='unmount' and len(rest)==2:
            mount,device=rest
            if not mount.startswith('/Volumes/') or not any(r['mount']==mount and r['device']==device for r in system_disks()): raise ValueError('Volume changed; refresh')
            if not re.fullmatch(r'/dev/disk\d+(?:s\d+)*',device): raise ValueError('Not a local disk volume')
            sys_text(['/usr/sbin/diskutil','unmount',mount],15)
            return {'message':'Volume unmounted','rows':system_disks()}
        if op=='services' and not rest: return {'rows':system_services()}
        if op=='service' and len(rest)==2:
            name,action=rest
            if action not in ('start','stop','restart'): raise ValueError('Unknown service action')
            service=next((r for r in system_services() if r['name']==name),None)
            if not service: raise ValueError('Unknown or changed Homebrew service')
            if service['user']=='root': raise ValueError('Root-managed service; no sudo operations')
            sys_text([finder_tool('brew'),'services',action,name],45)
            return {'message':action+' completed','rows':system_services()}
        if op=='brightness' and not rest: return system_brightness()
        if op=='brightness-set' and len(rest)==2:
            ident,raw=rest
            if not re.fullmatch(r'0x[0-9a-f]+',ident): raise ValueError('Invalid display ID')
            percent=int(raw)
            if not 10<=percent<=100 or not any(r['id']==ident for r in system_brightness()['rows']): raise ValueError('Display not adjustable or disconnected')
            sys_text([finder_tool('brightness'),'-d',ident,str(percent/100)],5)
            data=system_brightness(); actual=next((r['percent'] for r in data['rows'] if r['id']==ident),None)
            if actual is None or abs(actual-percent)>5: data['error']='Brightness change not confirmed'
            else: data['message']=f'Brightness {actual}%'
            return data
        raise ValueError('Unknown system operation')
    except (OSError,ValueError,subprocess.TimeoutExpired,TypeError,KeyError) as e:
        return {'error':str(e)[:350]}


if __name__=='__main__':
    if len(sys.argv)>=2 and sys.argv[1]=='system':
        print(json.dumps(system_dispatch(sys.argv[2:]),ensure_ascii=True))
    elif len(sys.argv)>=2 and sys.argv[1]=='finder':
        print(json.dumps(finder_dispatch(sys.argv[2:]),ensure_ascii=True))
    elif len(sys.argv)==2 and sys.argv[1]=='serial-worker':
        serial_worker()
    elif len(sys.argv)==7 and sys.argv[1]=='nvim-action':
        print(json.dumps(nvim_action(sys.argv[2:])))
    elif len(sys.argv)==4 and sys.argv[1]=='project-worker':
        project_worker(sys.argv[2],sys.argv[3])
    elif len(sys.argv)>=5 and sys.argv[1]=='workspace':
        print(json.dumps(workspace(sys.argv[2:]),ensure_ascii=True))
    elif len(sys.argv)==4 and sys.argv[1]=='insert':
        expected,command=sys.argv[2:]
        current=tty(); current_state=state(current)
        if current==expected and current_state and not current_state['running'] and len(command)<=4096 and not any(ord(c)<32 or ord(c)==127 for c in command):
            # Pass values as argv, not interpolated AppleScript code.
            script='on run argv\n tell application "iTerm2"\n if not (exists current window) then return\n tell current session of current window\n if tty is (item 1 of argv) then write text (item 2 of argv) newline NO\n end tell\n end tell\nend run'
            run(['/usr/bin/osascript','-e',script,expected,command])
    else:
        print(json.dumps(snapshot(sys.argv[1] if len(sys.argv)>1 else 'base'),ensure_ascii=False))
