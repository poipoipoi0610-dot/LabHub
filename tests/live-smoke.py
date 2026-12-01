"""Exercise real Linux collection, authenticated transport and restart persistence.
Run: python3 tests/live-smoke.py dist/labhub
"""
import json, pathlib, socket, subprocess, sys, tempfile, time, urllib.request
binary=str(pathlib.Path(sys.argv[1] if len(sys.argv)>1 else 'dist/labhub').resolve())
with tempfile.TemporaryDirectory(prefix='labhub-smoke-') as directory:
    root=pathlib.Path(directory)
    with socket.socket() as sock:
        sock.bind(('127.0.0.1',0)); port=sock.getsockname()[1]
    url=f'http://127.0.0.1:{port}'
    def run(*args):
        return subprocess.run([binary,*args],cwd=root,check=True,capture_output=True,text=True)
    run('init','--config','hub.json')
    run('pair','--config','hub.json','--id','linux-test','--name','Live Linux','--url',url,'--out','linux.agent.json')
    token=json.loads((root/'hub.json').read_text())['viewer_token']
    def get(path,auth=False):
        request=urllib.request.Request(url+path,headers={'Authorization':'Bearer '+token} if auth else {})
        with urllib.request.urlopen(request,timeout=3) as response:
            return json.load(response)
    def start():
        process=subprocess.Popen([binary,'hub','--config',str(root/'hub.json'),'--listen',f'127.0.0.1:{port}'],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
        for _ in range(50):
            try: get('/api/health'); return process
            except Exception: time.sleep(.1)
        process.terminate(); raise RuntimeError('hub did not start')
    hub=start(); agent=None
    try:
        assert get('/api/devices',True)['devices'][0]['status']=='pending'
        run('agent','--config','linux.agent.json','--once')
        device=get('/api/devices',True)['devices'][0]
        assert device['status']=='online'
        assert device['snapshot']['memory']['total']>0
        assert device['snapshot']['disks'] and device['snapshot']['ips']
        hub.terminate(); hub.wait(timeout=5); hub=start()
        assert get('/api/devices',True)['devices'][0]['snapshot']['memory']['total']>0
        agent=subprocess.Popen([binary,'agent','--config',str(root/'linux.agent.json')],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
        time.sleep(2)
        def metrics(process):
            values=pathlib.Path(f'/proc/{process.pid}/stat').read_text().split()
            status=pathlib.Path(f'/proc/{process.pid}/status').read_text().splitlines()
            rss=next(line for line in status if line.startswith('VmRSS:')).split()[1]
            return int(values[13])+int(values[14]),int(rss)
        initial={name:metrics(process) for name,process in [('hub',hub),('agent',agent)]}
        begin=time.monotonic(); time.sleep(20); elapsed=time.monotonic()-begin
        final={name:metrics(process) for name,process in [('hub',hub),('agent',agent)]}
        import os
        tick=os.sysconf(os.sysconf_names['SC_CLK_TCK'])
        print(json.dumps({'result':'passed','platform':'linux/amd64','sample_seconds':round(elapsed,1),'measurements':{name:{'rss_mib':round(after[1]/1024,2),'average_cpu_percent_one_core':round((after[0]-initial[name][0])/tick/elapsed*100,3)} for name,after in final.items()},'disk_count':len(device['snapshot']['disks']),'ip_count':len(device['snapshot']['ips']),'gpu_count':len(device['snapshot']['gpus'])},indent=2))
    finally:
        for process in (agent,hub):
            if process and process.poll() is None:
                process.terminate(); process.wait(timeout=5)
