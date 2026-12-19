@echo off
setlocal DisableDelayedExpansion
set "BAT33=%~f0"
set "ZIP33=%~1"
echo V33 - Mesh deformation trials
py -3 -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto fallback
set "RUN33=py -3"
goto run
:fallback
set "RUN33=python"
:run
%RUN33% -c "import os;p=os.environ['BAT33'];exec(compile(open(p,encoding='utf-8-sig').read().split('\n# PY33\n',1)[1],p,'exec'))"
set "RC33=%errorlevel%"
if not "%RC33%"=="0" echo Check the error above. Python 3.8 or newer and the V31 ZIP are required.
pause
exit /b %RC33%
# PY33
import csv, io, math, os, sys, zipfile, re
from pathlib import Path
from datetime import datetime

def check(ok,msg):
    if not ok:
        raise ValueError(msg)

def mesh(data):
    v,f=[],[]
    for line in data.splitlines():
        if line.startswith('v '):
            p=tuple(map(float,line.split()[1:]))
            check(len(p)==3 and all(abs(x)<1e10 for x in p),'Invalid OBJ position')
            v.append(p)
        elif line.startswith('f '):
            ids=tuple(int(x.split('/')[0])-1 for x in line.split()[1:])
            check(len(set(ids))==len(ids)==3 and min(ids)>=0 and max(ids)<len(v),'Invalid OBJ triangle')
            f.append(ids)
    check(f,'No triangles found')
    return v,f

def evaluate(rest,pos,edges,weights,prior,expected,pose,logs,details):
    active=[]
    fixed={}
    def bad(r):
        return r<0.5 or r>1.5
    for a,b in edges:
        length=math.dist(rest[a],rest[b])
        check(length>=1e-6,'Unmeasurable rest edge')
        x,y,z=[i-j for i,j in zip(pos[a],pos[b])]
        w=(weights[a]-weights[b])/255
        if w:
            active.append(((a,b),x*x,y,z,w,length))
        else:
            fixed[a,b]=math.sqrt(x*x+y*y+z*z)/length
    fixed_bad={k:v for k,v in fixed.items() if bad(v)}
    fixed_stats=(sum((r-1)**2 for r in fixed.values()),min(fixed.values(),default=math.inf),max(fixed.values(),default=0))
    cache={}
    def score(offset):
        if offset in cache:
            return cache[offset]
        dy,dz=offset
        strain,lo,hi=fixed_stats
        out=fixed_bad.copy()
        for key,xx,y,z,w,length in active:
            r=math.sqrt(xx+(y+w*dy)**2+(z+w*dz)**2)/length
            strain+=(r-1)**2
            lo=min(lo,r)
            hi=max(hi,r)
            if bad(r):
                out[key]=r
        cache[offset]=(out,strain,lo,hi)
        return cache[offset]
    base=score((0,0))
    check(set(base[0])==expected,pose+' baseline edge IDs differ from V30')
    for offset,row in prior.items():
        out,s,lo,hi=score(offset)
        check(len(out)==int(row['BadEdges']) and all(math.isclose(x,float(row[k]),abs_tol=0.0001,rel_tol=0.001) for x,k in [(s,'SquaredStrain'),(lo,'MinRatio'),(hi,'MaxRatio')]),pose+' failed V31 trial reproduction at '+str(offset))
    old=min(prior,key=lambda o:float(prior[o]['SquaredStrain']))
    ref=score(old)
    def eligible(m):
        return m[0].keys()<=ref[0].keys() and m[1]<=ref[1] and m[2]>=ref[2] and m[3]<=ref[3]
    def rank(o):
        out,s,lo,hi=cache[o]
        return len(out),s,abs(o[0])+abs(o[1]),o
    center=(0,0)
    for step,radius in [(0.005,6),(0.001,5),(0.0002,5)]:
        for i in range(-radius,radius+1):
            for j in range(-radius,radius+1):
                offset=(round(center[0]+step*i,6),round(center[1]+step*j,6))
                if max(map(abs,offset))<=0.03:
                    score(offset)
        center=min((o for o in cache if eligible(cache[o])),key=rank)
    best=cache[center]
    for o,m in cache.items():
        logs.append([pose,*o,len(m[0]),m[1],m[2],m[3],eligible(m),o==center])
    for a,b in sorted(set(base[0])|set(ref[0])|set(best[0])):
        def ratio(o):
            diff=(weights[a]-weights[b])/255
            return math.dist([x+diff*d for x,d in zip(pos[a],(0,*o))],pos[b])/math.dist(rest[a],rest[b])
        details.append([pose,a,b,ratio((0,0)),ratio(old),ratio(center),'OPEN' if (a,b) in best[0] else 'Within range'])
    return [pose,len(cache),len(base[0]),len(ref[0]),len(best[0]),*center,best[2],best[3],ref[1],best[1],max(map(abs,center))==0.03]

def run(path):
    logs,details,summary=[],[],[]
    with zipfile.ZipFile(path) as z:
        def read(name):
            matches=[i for i in z.infolist() if i.filename.replace(chr(92),'/').split('/')[-1]==name]
            check(len(matches)==1 and matches[0].file_size<32000000,'Missing, duplicate or oversized '+name+' in V31 ZIP')
            return z.read(matches[0]).decode('utf-8-sig')
        def rows(name):
            return list(csv.DictReader(io.StringIO(read(name)),strict=True))
        rest,faces=mesh(read('V28_Rest.obj'))
        edges=sorted({tuple(sorted((f[i],f[i-1]))) for f in faces for i in range(3)})
        audit=rows('V30_Export_Audit.csv')
        check(len(audit)==4 and all((len(rest),len(faces),len(edges))==tuple(int(r[k]) for k in ('Vertices','Faces','UniqueEdges')) for r in audit),'Export counts disagree')
        print('Vertices',len(rest),'Triangles',len(faces),'Unique edges',len(edges),flush=True)
        offsets={}
        count=0
        for line in read('c001_packed.obj').splitlines():
            if line.startswith('o '):
                key=int(line.rsplit('_',1)[1])
                check(key not in offsets,'Duplicate mesh offset')
                offsets[key]=[count,0]
            elif line.startswith('v '):
                offsets[key][1]+=1
                count+=1
        check(count==len(rest),'Mesh layout mismatch')
        bones=rows('V23_Bones.csv')
        parents={int(r['Id']):int(r['Parent']) for r in bones}
        check(len(parents)==len(bones),'Duplicate bone ID')
        chains={}
        for bone in parents:
            chain=set()
            p=bone
            while p!=-1:
                check(p in parents and p not in chain,'Invalid bone hierarchy')
                chain.add(p)
                p=parents[p]
            chains[bone]=chain
        skin=[[] for _ in rest]
        for r in rows('V27_Skin_Global.csv'):
            start,size=offsets[int(r['MeshOffset'])]
            i,b,w=map(int,(r['Vertex'],r['BoneId'],r['WeightByte']))
            check(0<=i<size and b in parents and 0<w<=255,'Invalid influence')
            skin[start+i].append((b,w))
        check(all(sum(w for b,w in group)==255 for group in skin),'Weight total error')
        trials=rows('V31_Pivot_Trials.csv')
        broken=rows('V30_Distorted_Edges.csv')
        poses=[r for r in rows('V28_Pose_Audit.csv') if r['Pose']!='Rest']
        check(len(poses)==len({r['Pose'] for r in poses})==3 and len(trials)==27,'Incomplete pose or trial list')
        for r in poses:
            name=r['Pose']
            check(re.fullmatch('[A-Za-z0-9_]+',name),'Invalid pose name')
            print('Testing',name,flush=True)
            pos,topology=mesh(read('V28_'+name+'.obj'))
            check(len(pos)==len(rest) and topology==faces,'Pose topology mismatch')
            target,=[int(b['Id']) for b in bones if b['Name']==r['Bone']]
            weights=[sum(w for b,w in group if target in chains[b]) for group in skin]
            prior={(float(t['DeltaY']),float(t['DeltaZ'])):t for t in trials if t['Pose']==name}
            check(set(prior)=={o for d in (0,-.005,.005,-.01,.01) for o in [(0,d),(d,0)]},'Unexpected trial grid')
            expected={tuple(sorted((int(t['VertexA']),int(t['VertexB'])))) for t in broken if t['Pose']==name}
            summary.append(evaluate(rest,pos,edges,weights,prior,expected,name,logs,details))
    status=['V33 mesh measurements','Reproduced 27 prior trials using rounded OBJ coordinates.','Ratios outside 0.5 to 1.5 are flagged. Edge IDs start at zero.',
            'Candidates use weighted Y/Z translations at the supplied pose angles. Original bind locations remain unverified.',
            'Selection requires no new flagged edges and no worse total squared strain, minimum or maximum ratio than the V31 winner.',
            'The search is bounded and local. No mesh was modified.']
    for r in summary:
        status.append(f'{r[0]} | baseline {r[2]} | V31 {r[3]} | V33 candidate {r[4]} | trials {r[1]}')
    print(*status,sep='\n')
    output=path.parent/('V33_Diagnostics_'+datetime.now().strftime('%Y%m%d_%H%M%S_%f')+'.zip')
    with zipfile.ZipFile(output,'x',zipfile.ZIP_DEFLATED) as out:
        out.writestr('V33_Status.txt','\n'.join(status)+'\n')
        for name,header,data in [('Summary','Pose Trials BaselineBad V31Bad V33Bad DeltaY DeltaZ MinRatio MaxRatio V31Strain V33Strain AtLimit',summary),('Trials','Pose DeltaY DeltaZ BadEdges Strain MinRatio MaxRatio Eligible Selected',logs),('Edges','Pose VertexA VertexB BaselineRatio V31Ratio V33Ratio Status',details)]:
            buf=io.StringIO(newline='')
            writer=csv.writer(buf)
            writer.writerow(header.split())
            writer.writerows(data)
            out.writestr('V33_'+name+'.csv',buf.getvalue())
    with zipfile.ZipFile(output) as out:
        check(out.testzip() is None,'Output integrity failure')
    print('Verified output',output)

if __name__=='__main__':
    try:
        arg=os.getenv('ZIP33')
        if not arg:
            folder=Path(os.environ['BAT33']).resolve().parent
            options=list(folder.glob('V31_Diagnostics*.zip'))
            arg=str(options[0]) if len(options)==1 else input('Drag the V31 Diagnostics ZIP here and press Enter > ').strip().strip('"')
        run(Path(arg).resolve())
    except Exception as exc:
        print('ERROR',type(exc).__name__,exc)
        sys.exit(1)
