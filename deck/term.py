import sys,html,subprocess,os
# usage: term.py input.txt output.png [width] [title]
src,out=sys.argv[1],sys.argv[2]
width=int(sys.argv[3]) if len(sys.argv)>3 else 1100
title=sys.argv[4] if len(sys.argv)>4 else ''
lines=open(src).read().rstrip('\n').split('\n')
body=''
for l in lines:
    e=html.escape(l)
    if '[PASS]' in l or 'passed' in l.lower() and 'failed' in l.lower() or l.strip().startswith('✓') or 'PASS' in l.split()[:2]:
        e=f'<span class="ok">{e}</span>'
    body+=e+'\n'
h=f'''<html><body style="margin:0;background:#0d1b22"><div style="width:{width}px;box-sizing:border-box;padding:18px 22px;background:#0d1b22;color:#d7e3dd;font:15px/1.38 'Liberation Mono',monospace">
<div style="color:#7fa39b;margin-bottom:10px">{html.escape(title)}</div><pre style="margin:0;white-space:pre">{body}</pre></div>
<style>.ok{{color:#7fd6b2}}</style></body></html>'''
p=out+'.html'; open(p,'w').write(h)
n=len(lines)
H=int(n*15*1.38+70)
subprocess.run(['google-chrome','--headless=new','--no-sandbox','--disable-gpu','--hide-scrollbars',f'--window-size={width},{H}',f'--screenshot={out}',f'file://{os.path.abspath(p)}'],capture_output=True,timeout=120)
os.remove(p)
print(out,width,H)
