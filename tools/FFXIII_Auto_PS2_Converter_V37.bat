@echo off
setlocal DisableDelayedExpansion
set "BAT37=%~f0"
set "ZIP37=%~1"
echo V37 - Mesh deformation trials
py -3 -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto fallback
set "RUN37=py -3"
goto run
:fallback
set "RUN37=python"
:run
%RUN37% -c "import os;p=os.environ['BAT37'];exec(compile(open(p,encoding='utf-8-sig').read().split('\n# PY37\n',1)[1],p,'exec'))"
set "RC37=%errorlevel%"
if not "%RC37%"=="0" echo Check the error above. Python 3.8 or newer and the V31 ZIP are required.
pause
exit /b %RC37%
# PY37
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

def sweep(rest,pos,edges,weights,pose,angle,axis,pivot,summary,angles,changes,risks,review,report,records,search,edits,corrections,sweep36,detail36,poses37):
    check(abs(angle)==15 and abs(math.hypot(*axis)-1)<1e-5,'Unexpected rotation input')
    dy,dz=summary[5:7]
    # Rodrigues rotation about the fitted local X axis. The translation
    # is extrapolated linearly from the supplied single-angle experiment.
    def displacement(p,a):
        x,y,z=[i-j for i,j in zip(p,pivot)]
        u,v,w=axis
        dot=x*u+y*v+z*w
        s=math.sin(math.radians(a))
        c=1-math.cos(math.radians(a))
        return (s*(v*z-w*y)+c*(dot*u-x),
                s*(w*x-u*z)+c*(dot*v-y)+dy*a/angle,
                s*(u*y-v*x)+c*(dot*w-z)+dz*a/angle)
    wt=[w/255 for w in weights]
    delta=[displacement(p,angle) for p in rest]
    err=max(math.dist(q,[x+w*(d-t) for x,d,t in zip(p,dd,(0,dy,dz))])
            for p,q,w,dd in zip(rest,pos,wt,delta))
    check(err<0.000002,pose+' reference rotation mismatch '+str(err))
    moving=[(i,j,math.dist(rest[i],rest[j])) for i,j in edges if weights[i] or weights[j]]
    def ratio(i,j,length,disp,W):
        return math.sqrt(sum((a-b+W[i]*x-W[j]*y)**2 for a,b,x,y in zip(rest[i],rest[j],disp[i],disp[j])))/length
    targets=[(i,j) for i,j,l in moving if not .5<=ratio(i,j,l,delta,wt)<=1.5]
    check(len(targets)==summary[4],'Flag count mismatch after reconstruction')
    neighbors={}
    for i,j in targets:
        neighbors.setdefault(i,set()).add(j)
        neighbors.setdefault(j,set()).add(i)
    patch=[e for e in moving if e[0] in neighbors or e[1] in neighbors]
    check(all(weights[i]>0 for i in neighbors),'Patch would extend beyond tested neighborhood')
    trials=[]
    for step in range(121 if targets else 1):
        W=wt.copy()
        for i,adj in neighbors.items():
            mean=sum(wt[j] for j in adj)/len(adj)
            W[i]+=(step%11 if mean>wt[i] else step//11)/20*(mean-wt[i])
        trials.append((W,[]))
    for a in range(-20,21,5):
        disp=[displacement(p,a) if w else (0,0,0) for p,w in zip(rest,wt)]
        fixed=[]
        for i,j,l in moving:
            if i not in neighbors and j not in neighbors:
                fixed.append((i,j,ratio(i,j,l,disp,wt)))
        outside={(i,j):r for i,j,r in fixed if not .5<=r<=1.5}
        strain=sum((r-1)**2 for _,_,r in fixed)
        lo=min([1]+[r for _,_,r in fixed])
        hi=max([1]+[r for _,_,r in fixed])
        for W,results in trials:
            bad=outside.copy()
            low,high,total=lo,hi,strain
            for i,j,l in patch:
                r=ratio(i,j,l,disp,W)
                low,high,total=min(low,r),max(high,r),total+(r-1)**2
                if not .5<=r<=1.5:
                    bad[i,j]=r
            results.append((a,bad,low,high,total))
    baseline=trials[0][1]
    def safe(results):
        return all(b.keys()<=old[1].keys() and lo>=old[2]-1e-9 and hi<=old[3]+1e-9 and s<=old[4]+1e-9
                   for (_,b,lo,hi,s),old in zip(results,baseline))
    best=min((k for k,(_,results) in enumerate(trials) if safe(results)),
             key=lambda k:(len(trials[k][1][int((angle+20)/5)][1]),sum(len(r[1]) for r in trials[k][1]),sum(r[4] for r in trials[k][1]),k))
    for k,(_,rr) in enumerate(trials):
        new=sum(len(r[1].keys()-o[1].keys()) for r,o in zip(rr,baseline))
        worse=sum(r[4]>o[4]+1e-9 for r,o in zip(rr,baseline))
        extrema=sum(r[2]<o[2]-1e-9 or r[3]>o[3]+1e-9 for r,o in zip(rr,baseline))
        review.append([pose,k,k%11/20,k//11/20,len(rr[int((angle+20)/5)][1]),sum(len(r[1]) for r in rr),new,worse,extrema,safe(rr),k==best])
    W,results=trials[best]
    for i in sorted(neighbors):
        changes.append([pose,i,wt[i],W[i],best])
    for (a,b,lo,hi,s),old in zip(results,baseline):
        angles.append([pose,a,len(old[1]),len(b),lo,hi,s,old[4],best,err])
        for (i,j),r in old[1].items():
            risks.append([pose,a,i,j,r,b.get((i,j),'Within range')])
    # Fit on V34's nine angles, then independently measure intermediate angles.
    flagged=set().union(*(set(row[1]) for row in results))
    core={i for pair in flagged for i in pair}
    adj={}
    for i,j in edges:
        adj.setdefault(i,[]).append(j)
        adj.setdefault(j,[]).append(i)
    region=set(core)
    for _ in range(2):
        region.update(j for i in list(region) for j in adj[i])
    patch35=[(i,j,math.dist(rest[i],rest[j])) for i,j in edges if i in region or j in region]
    outer=[e for e in moving if e[0] not in region and e[1] not in region]
    def prepare(a):
        disp={i:displacement(rest[i],a) for i in region.union(j for i in region for j in adj[i])}
        data=[]
        for i,j,l in patch35:
            x,y,z=[u-v for u,v in zip(rest[i],rest[j])]
            data.append((i,j,l,x,y,z,*disp[i],*disp[j]))
        return data
    def measure(data,w):
        out={}
        s,low,high=0,1,1
        for i,j,l,x,y,z,u,v,t,h,k,m in data:
            f,g=w[i],w[j]
            X,Y,Z=x+u*f-h*g,y+v*f-k*g,z+t*f-m*g
            r=math.sqrt(X*X+Y*Y+Z*Z)/l
            s+=(r-1)**2
            low=min(low,r)
            high=max(high,r)
            if r<.5 or r>1.5:
                out[i,j]=r
        return out,s,low,high
    data={a:prepare(a) for a in range(-20,21)}
    start={a:measure(d,W) for a,d in data.items()}
    for a,b,*_ in results:
        check(set(start[a][0])==set(b),'V34 edge replay mismatch')
    def admissible(a,r):
        b,s,l,h=start[a]
        return r[0].keys()<=b.keys() and r[1]<=s+1e-9 and r[2]>=l-1e-9 and r[3]<=h+1e-9
    fit=range(-20,21,5)
    options=[(0,0,W)]
    if core:
        smooth=W.copy()
        for iteration in range(1,17):
            prev=smooth.copy()
            for i in sorted(region):
                smooth[i]=(prev[i]+sum(prev[j] for j in adj[i])/len(adj[i]))/2
            for cap in (.05,.1,.15,.2,.25,.3):
                trial={i:max(W[i]-cap,min(W[i]+cap,smooth[i])) for i in region}
                for i,j,_ in patch35:
                    trial.setdefault(i,W[i])
                    trial.setdefault(j,W[j])
                options.append((iteration,cap,trial))
    ranked=[]
    for n,(it,cap,candidate) in enumerate(options):
        stats=[measure(data[a],candidate) for a in fit]
        ok=all(admissible(a,r) for a,r in zip(fit,stats))
        count=sum(len(r[0]) for r in stats)
        energy=sum(r[1] for r in stats)
        search.append([pose,n,it,cap,count,energy,ok])
        if ok:
            ranked.append((count,energy,n))
    _,_,chosen=min(ranked)
    it,cap,candidate=options[chosen]
    final=W.copy()
    for i in sorted(region):
        final[i]=candidate[i]
    if not all(admissible(a,measure(d,final)) for a,d in data.items()):
        chosen=0
        final=W.copy()
        print(pose,'Intermediate check failed. Keeping V34.')
    for i in sorted(region):
        if W[i]!=final[i]:
            edits.append([pose,i,W[i],final[i],chosen])
    remaining=set()
    for a in data:
        disp=[displacement(p,a) if w else (0,0,0) for p,w in zip(rest,W)]
        outside={(i,j):ratio(i,j,l,disp,W) for i,j,l in outer}
        outside_bad={k:v for k,v in outside.items() if not .5<=v<=1.5}
        fixed_energy=sum((r-1)**2 for r in outside.values())
        b,s,l,h=start[a]
        after,energy,low,high=measure(data[a],final)
        check(admissible(a,(after,energy,low,high)),'Regression detected')
        before=b.copy()
        before.update(outside_bad)
        after.update(outside_bad)
        if a in fit:
            remaining.update(after)
        for i,j in sorted(before):
            value=ratio(i,j,math.dist(rest[i],rest[j]),{i:displacement(rest[i],a),j:displacement(rest[j],a)},final)
            records.append([pose,a,i,j,before[i,j],value,'OPEN' if (i,j) in after else 'Within range'])
        report.append([pose,a,'Fit' if a in fit else 'Intermediate',len(before),len(after),min(low,min(outside.values(),default=1)),max(high,max(outside.values(),default=1)),s+fixed_energy,energy+fixed_energy,chosen])
    # Keep the V35 replay intact. Optimize a bounded local correction on four angles.
    ref={a:measure(d,final) for a,d in data.items()}
    keys=set().union(*(set(row[0]) for row in ref.values()))
    nodes={i for pair in keys for i in pair}
    nodes.update(j for i in list(nodes) for j in adj[i] if j in region)
    nodes.intersection_update(region)
    fit36=(-20,-10,10,20)
    local={i:[] for i in nodes}
    for a in fit36:
        for edge in data[a]:
            for i in edge[:2]:
                if i in nodes:
                    local[i].append(edge)
    candidate=final.copy()
    def loss(i,value):
        candidate[i]=value
        score=4*(value-final[i])**2
        for a,b,l,x,y,z,u,v,t,h,k,m in local[i]:
            f,g=candidate[a],candidate[b]
            X,Y,Z=x+u*f-h*g,y+v*f-k*g,z+t*f-m*g
            deviation=abs(math.sqrt(X*X+Y*Y+Z*Z)/l-1)
            score+=deviation**2+60*max(0,deviation-.45)**2
        return score
    def passes(before,after):
        return (after[0].keys()<=before[0].keys() and after[1]<=before[1]+1e-9
                and after[2]>=before[2]-1e-9 and after[3]<=before[3]+1e-9)
    for step in (.04,.02,.01,.005,.0025,.00125):
        for repeat in range(4):
            for i in sorted(nodes,reverse=bool(repeat%2)):
                x=candidate[i]
                choices=[x]+[y for y in (x-step,x+step) if 0<=y<=1 and abs(y-final[i])<=.12+1e-12]
                candidate[i]=min(choices,key=lambda y:loss(i,y))
    if any(not passes(ref[a],measure(d,candidate)) for a,d in data.items()):
        print('Rejected local refinement',pose)
        candidate=final.copy()
    for i in sorted(nodes):
        if candidate[i]!=final[i]:
            corrections.append([pose,i,final[i],candidate[i]])
    unresolved=set()
    for half in range(-40,41):
        a=half/2
        d=data[a] if a in data else prepare(a)
        old=measure(d,final)
        new=measure(d,candidate)
        check(passes(old,new),pose+' half-degree regression at '+str(a))
        disp=[displacement(p,a) if w else (0,0,0) for p,w in zip(rest,W)]
        fixed=[(i,j,ratio(i,j,l,disp,W)) for i,j,l in outer]
        shared={(i,j):r for i,j,r in fixed if r<.5 or r>1.5}
        extra=sum((r-1)**2 for i,j,r in fixed)
        old[0].update(shared)
        new[0].update(shared)
        unresolved.update(new[0])
        for i,j in sorted(old[0]):
            v=ratio(i,j,math.dist(rest[i],rest[j]),{i:displacement(rest[i],a),j:displacement(rest[j],a)},candidate)
            detail36.append([pose,a,i,j,old[0][i,j],v,'OPEN' if (i,j) in new[0] else 'Within range'])
        sweep36.append([pose,a,'Fit' if a in fit36 else ('Intermediate' if half%2 else 'Replay'),len(old[0]),len(new[0]),min(new[2],min((r for i,j,r in fixed),default=1)),max(new[3],max((r for i,j,r in fixed),default=1)),extra+old[1],extra+new[1]])
    poses37[pose]=[tuple(x+w*d for x,d in zip(p,displacement(p,angle))) for p,w in zip(rest,candidate)]
    return f'{pose} | {len(keys)} V35 distinct edges at integer angles | {len(unresolved)} remaining over all 81 sampled angles'

import struct,zlib

def preview37(points,faces):
    # Orthographic, flat-shaded preview with depth testing.
    w,h=540,720
    color=bytearray(bytes((18,24,36))*w*h)
    depth=[-math.inf]*(w*h)
    pts=[(.8660254*x+.5*z,-y,.8660254*z-.5*x) for x,y,z in points]
    xs,ys,_=zip(*pts)
    scale=min((w-40)/(max(xs)-min(xs)),(h-40)/(max(ys)-min(ys)))
    cx,cy=(max(xs)+min(xs))/2,(max(ys)+min(ys))/2
    pts=[((x-cx)*scale+w/2,(y-cy)*scale+h/2,z*scale) for x,y,z in pts]
    for i,j,k in faces:
        x,y,z=pts[i]
        a,b,c=pts[j]
        d,e,f=pts[k]
        u,v,t=a-x,b-y,c-z
        r,s,q=d-x,e-y,f-z
        det=u*s-v*r
        if abs(det)<1e-9:continue
        nx,ny=v*q-t*s,t*r-u*q
        light=abs(-.4*nx-.5*ny+.765*det)/math.hypot(nx,ny,det)
        rgb=bytes(int(35+ch*light) for ch in (147,176,208))
        for Y in range(math.ceil(min(y,b,e)),math.floor(max(y,b,e))+1):
            for X in range(math.ceil(min(x,a,d)),math.floor(max(x,a,d))+1):
                m=((X-x)*s-(Y-y)*r)/det
                n=(u*(Y-y)-v*(X-x))/det
                if m<0 or n<0 or m+n>1:continue
                idx=Y*w+X
                zz=z+m*t+n*q
                if zz>depth[idx]:
                    depth[idx]=zz
                    color[idx*3:idx*3+3]=rgb
    def chunk(tag,body):
        return struct.pack('>I',len(body))+tag+body+struct.pack('>I',zlib.crc32(tag+body))
    raw=b''.join(b'\0'+color[i:i+3*w] for i in range(0,len(color),3*w))
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b'')

def export37(path,rest,faces,edges,poses,stamp):
    outpath=path.parent/('V37_Models_'+stamp+'.zip')
    with zipfile.ZipFile(path) as src:
        items=[i for i in src.infolist() if i.filename.replace(chr(92),'/').split('/')[-1]=='V30_Textured_Poses.zip']
        check(len(items)==1 and items[0].file_size<64000000,'Missing or ambiguous textured pose ZIP')
        nested=io.BytesIO(src.read(items[0]))
    with zipfile.ZipFile(nested) as assets:
        def asset(name):
            check(assets.namelist().count(name)==1 and assets.getinfo(name).file_size<16000000,'Invalid resource '+name)
            return assets.read(name)
        template=asset('Rest.obj').decode('utf-8-sig')
        resources={'candidate.mtl':asset('candidate.mtl')}
        materials=set()
        for line in resources['candidate.mtl'].decode('utf-8-sig').splitlines():
            if not line.strip():continue
            kind,*fields=line.split()
            check(kind in ('newmtl','Kd','illum','map_Kd'),'Unexpected MTL directive')
            if kind=='newmtl':materials.add(fields[0])
            if kind=='map_Kd':
                name,=fields
                check(re.fullmatch(r'[A-Za-z0-9_-]+\.png',name),'Invalid texture name')
                resources[name]=asset(name)
                check(resources[name].startswith(b'\x89PNG\r\n\x1a\n'),'Invalid texture signature')
    original,topology=mesh(template)
    check(rest==original and topology==faces,'Textured mesh differs from rest geometry')
    lines=template.splitlines()
    uv=[tuple(map(float,l.split()[1:])) for l in lines if l.startswith('vt ')]
    check(uv and all(len(p)==2 and all(map(math.isfinite,p)) for p in uv),'Invalid texture coordinates')
    check('mtllib candidate.mtl' in lines and len(resources)>1,'Missing material library or texture maps')
    for l in lines:
        if not l.strip():continue
        kind,*fields=l.split()
        check(kind in ('mtllib','o','usemtl','v','vn','vt','f'),'Unexpected OBJ directive')
        if kind=='mtllib':check(fields==['candidate.mtl'],'Unexpected material path')
        if kind=='usemtl':check(fields[0] in materials,'Missing material')
        if kind=='f':
            for field in fields:
                v,t,n=map(int,field.split('/'))
                check(v==n and 1<=t<=len(uv),'Invalid face binding')
    audit=[]
    check(len(poses)==3,'Expected three corrected poses')
    payload=io.BytesIO()
    with zipfile.ZipFile(payload,'w',zipfile.ZIP_DEFLATED) as out:
        for name,blob in resources.items():out.writestr(name,blob)
        for name,points in [('Rest',rest),*poses.items()]:
            print('Exporting',name,flush=True)
            normals=[[0.,0.,0.] for p in points]
            for i,j,k in faces:
                x,y,z=points[i]
                a,b,c=points[j]
                d,e,f=points[k]
                u,v,t=a-x,b-y,c-z
                r,s,q=d-x,e-y,f-z
                normal=(v*q-t*s,t*r-u*q,u*s-v*r)
                check(math.hypot(*normal)>1e-14,'Degenerate triangle in '+name)
                for idx in (i,j,k):
                    for axis in range(3):normals[idx][axis]+=normal[axis]
            vi=ni=0
            text=[]
            for l in lines:
                if l.startswith('v '):
                    l='v %.10f %.10f %.10f'%points[vi]
                    vi+=1
                elif l.startswith('vn '):
                    norm=normals[ni]
                    length=math.hypot(*norm)
                    check(length>1e-14,'Undefined vertex normal')
                    l='vn %.9f %.9f %.9f'%tuple(c/length for c in norm)
                    ni+=1
                text.append(l)
            check(vi==ni==len(rest),'Attribute count mismatch')
            out.writestr(name+'.obj','\n'.join(text)+'\n')
            out.writestr(name+'_Shaded.png',preview37(points,faces))
    with zipfile.ZipFile(payload) as saved:
        check(saved.testzip() is None,'Model ZIP integrity error')
        for n,b in resources.items():check(saved.read(n)==b,'Resource changed')
        for name in ['Rest',*poses]:
            raw=saved.read(name+'.obj').decode()
            p,f=mesh(raw)
            check(f==faces and len(p)==len(rest),'Saved geometry mismatch')
            check([l for l in raw.splitlines() if not l.startswith(('v ','vn '))]==[l for l in lines if not l.startswith(('v ','vn '))],'UV or material binding changed')
            err=max(abs(math.hypot(*map(float,l.split()[1:]))-1) for l in raw.splitlines() if l.startswith('vn '))
            ratios=[math.dist(p[i],p[j])/math.dist(rest[i],rest[j]) for i,j in edges]
            check(err<1e-7 and min(ratios)>=.5 and max(ratios)<=1.5,'Saved mesh validation failed '+name)
            audit.append([name,len(p),len(f),len(uv),len(resources)-1,err,min(ratios),max(ratios)])
    check(payload.tell()<500000000 and len(payload.getbuffer())<500000000,'Model ZIP too large')
    with outpath.open('xb') as disk:disk.write(payload.getbuffer())
    print('Models and shaded previews',outpath)
    return audit

def run(path):
    poses37={}
    corrections,sweep36,detail36=[],[],[]
    report,records,search,edits=[],[],[],[]
    angles,changes,risks,notes,review=[],[],[],[],[]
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
            mat,=[m for m in rows('V24_Matrices.csv') if int(m['Id'])==target]
            bone,=[m for m in rows('V25_Aligned_Bones.csv') if int(m['Id'])==target]
            axis=tuple(float(mat['Global_M1'+k]) for k in '123')
            pivot=tuple(float(bone[k]) for k in 'XYZ')
            check(all(map(math.isfinite,pivot)),'Invalid fitted pivot')
            notes.append(sweep(rest,pos,edges,weights,name,int(r['Angle']),axis,pivot,summary[-1],angles,changes,risks,review,report,records,search,edits,corrections,sweep36,detail36,poses37))
    stamp=datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    audit37=export37(path,rest,faces,edges,poses37,stamp)
    status=['V37 static pose exports', 'Reference angles: left leg +15, right leg -15, left shoulder +15 degrees. See companion Models ZIP.', 'UV indices and candidate maps preserved. Shaded PNGs show geometry only. No animation rig or hardware validation.',*notes,
            'Simulated -20 to +20 degrees every half degree. Refinement uses +/-10 and +/-20 degrees. V35 replay checks all integer angles. V33 translations scale linearly with signed angle.',
            'Only the original signed 15 degree pose has a reference OBJ. Other angles are predictions.',
            'Local changes affect total subtree weights in memory only. They are not per-bone skinning instructions.',
            'Selection rejects new flagged edges or worse strain or extrema at any sampled angle within 1e-9 tolerance.',
            'V36 adjusts V35 aggregate weights by up to 0.12. See V37_Corrections.csv. The other replay tables cover earlier versions.','V33 reproduction follows','Reproduced 27 prior trials using rounded OBJ coordinates.','Ratios outside 0.5 to 1.5 are flagged. Edge IDs start at zero.',
            'Candidates use weighted Y/Z translations at the supplied pose angles. Original bind locations remain unverified.',
            'Selection requires no new flagged edges and no worse total squared strain, minimum or maximum ratio than the V31 winner.',
            'The search is bounded and local. No mesh was modified.']
    for r in summary:
        status.append(f'{r[0]} | baseline {r[2]} | V31 {r[3]} | V33 candidate {r[4]} | trials {r[1]}')
    print(*status,sep='\n')
    output=path.parent/('V37_Diagnostics_'+stamp+'.zip')
    with zipfile.ZipFile(output,'x',zipfile.ZIP_DEFLATED) as out:
        out.writestr('V37_Status.txt','\n'.join(status)+'\n')
        for name,header,data in [('Exports','Pose Vertices Faces UVs Maps MaxNormalLengthError MinRatio MaxRatio',audit37),('Sweep','Pose Degrees Sample V35Bad V36Bad MinRatio MaxRatio V35Strain V36Strain',sweep36),('Residuals','Pose Degrees VertexA VertexB V35Ratio V36Ratio Status',detail36),('Corrections','Pose Vertex V35Weight V36Weight',corrections),('Replay35Sweep','Pose Degrees Sample V34Bad V35Bad MinRatio MaxRatio V34Strain V35Strain Trial',report),('Replay35Flagged','Pose Degrees VertexA VertexB V34Ratio V35Ratio Status',records),('Replay35Candidates','Pose Trial Iterations Cap FitBad PatchStrain FitEligible',search),('Replay35Changes','Pose Vertex V34Weight V35Weight Trial',edits),('ReplayWeightTrials','Pose TrialID LowBlend HighBlend ReferenceBad TotalBad NewFlags WorseStrainAngles WorseExtremaAngles Eligible Selected',review),('ReplayAngles','Pose Degrees BeforeBad AfterBad MinRatio MaxRatio Strain PriorStrain TrialID ReferenceMaxError',angles),('ReplayWeights','Pose Vertex Before After TrialID',changes),('ReplayRiskEdges','Pose Degrees VertexA VertexB BeforeRatio AfterRatioOrStatus',risks),('Summary','Pose Trials BaselineBad V31Bad V33Bad DeltaY DeltaZ MinRatio MaxRatio V31Strain V33Strain AtLimit',summary),('Trials','Pose DeltaY DeltaZ BadEdges Strain MinRatio MaxRatio Eligible Selected',logs),('Edges','Pose VertexA VertexB BaselineRatio V31Ratio V33Ratio Status',details)]:
            buf=io.StringIO(newline='')
            writer=csv.writer(buf)
            writer.writerow(header.split())
            writer.writerows(data)
            out.writestr('V37_'+name+'.csv',buf.getvalue())
    with zipfile.ZipFile(output) as out:
        check(out.testzip() is None,'Output integrity failure')
    print('Verified output',output)

if __name__=='__main__':
    try:
        arg=os.getenv('ZIP37')
        if not arg:
            folder=Path(os.environ['BAT37']).resolve().parent
            options=list(folder.glob('V31_Diagnostics*.zip'))
            arg=str(options[0]) if len(options)==1 else input('Drag the V31 Diagnostics ZIP here and press Enter > ').strip().strip('"')
        run(Path(arg).resolve())
    except Exception as exc:
        print('ERROR',type(exc).__name__,exc)
        sys.exit(1)
