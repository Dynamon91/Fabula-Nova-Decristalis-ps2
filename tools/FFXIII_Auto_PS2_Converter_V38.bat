@echo off
setlocal DisableDelayedExpansion
set "BAT38=%~f0"
set "ZIP38=%~1"
echo V38 - Animated GLB export
py -3 -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto fallback
set "RUN38=py -3"
goto run
:fallback
set "RUN38=python"
:run
%RUN38% -c "import os;p=os.environ['BAT38'];exec(compile(open(p,encoding='utf-8-sig').read().split('\n# PY38\n',1)[1],p,'exec'))"
set "RC38=%errorlevel%"
if not "%RC38%"=="0" echo Check the error above. Python 3.8 or newer and the V37 Models ZIP are required.
pause
exit /b %RC38%
# PY38
import csv,io,json,math,os,re,struct,sys,zipfile
from datetime import datetime
from pathlib import Path

def check(ok,msg):
    if not ok: raise ValueError(msg)

def obj(text):
    p,n,uv,groups=[],[],[],{}
    active=None
    for line in text.splitlines():
        if not line.strip():continue
        kind,*fields=line.split()
        if kind in ('v','vn','vt'):
            values=tuple(map(float,fields))
            check(len(values)==(2 if kind=='vt' else 3) and all(math.isfinite(x) for x in values),'Invalid OBJ data')
            if kind=='vn':check(abs(math.hypot(*values)-1)<1e-5,'Invalid normal')
            {'v':p,'vn':n,'vt':uv}[kind].append(values)
        elif kind=='usemtl':
            active,=fields
            groups.setdefault(active,[])
        elif kind=='f':
            check(active and len(fields)==3,'Expected material and triangulated faces')
            face=[]
            for token in fields:
                a,b,c=map(int,token.split('/'))
                check(a==b==c and 1<=a<=len(p),'Expected aligned V37 indices')
                face.append(a-1)
            check(len(set(face))==3,'Repeated triangle index')
            groups[active].append(tuple(face))
    check(0<len(p)==len(n)==len(uv)<=65535 and groups and all(groups.values()),'Invalid V37 attribute counts')
    return p,n,uv,groups

def build(source):
    names=['Rest','LeftLeg','RightLeg','LeftShoulder']
    with zipfile.ZipFile(source) as src:
        def read(name):
            check(src.namelist().count(name)==1 and src.getinfo(name).file_size<16000000,'Missing, duplicate or oversized '+name+' in V37 Models ZIP')
            return src.read(name)
        poses=[obj(read(name+'.obj').decode('utf-8-sig')) for name in names]
        base,norm,uv,groups=poses[0]
        check(all(p[2:]==poses[0][2:] and len(p[0])==len(base) for p in poses),'Pose topology or UV mismatch')
        maps={}
        for line in read('candidate.mtl').decode('utf-8-sig').splitlines():
            if line.startswith('newmtl '): material=line.split()[1]
            if line.startswith('map_Kd '): maps[material]=line.split()[1]
        images={}
        for name in groups:
            key=maps[name]
            check(re.fullmatch(r'[A-Za-z0-9_-]+[.]png',key),'Invalid map name')
            if key not in images:
                images[key]=read(key)
                check(images[key].startswith(b'\x89PNG\r\n\x1a\n'),'Invalid PNG')
    print('Loaded',len(base),'vertices and',len(images),'candidate textures')
    doc=dict(asset={'version':'2.0','generator':'V38 Pose Preview'},scene=0,scenes=[{'nodes':[0]}],
             nodes=[{'mesh':0,'name':'Pose preview'}],accessors=[],bufferViews=[],images=[],textures=[],materials=[])
    blob=bytearray()
    def view(raw,target=None):
        blob.extend(bytes(-len(blob)%4))
        v=dict(buffer=0,byteOffset=len(blob),byteLength=len(raw))
        if target:v['target']=target
        doc['bufferViews'].append(v)
        blob.extend(raw)
        return len(doc['bufferViews'])-1
    def add(rows,size,target=None,index=False):
        fmt=struct.Struct('<'+('H' if index else 'f')*size)
        raw=b''.join(fmt.pack(*row) for row in rows)
        a=dict(bufferView=view(raw,target),componentType=5123 if index else 5126,count=len(rows),type={1:'SCALAR',2:'VEC2',3:'VEC3'}[size])
        bounds=list(zip(*fmt.iter_unpack(raw)))
        a.update(min=list(map(min,bounds)),max=list(map(max,bounds)))
        doc['accessors'].append(a)
        return len(doc['accessors'])-1
    for i,(name,raw) in enumerate(images.items()):
        doc['images'].append(dict(name=name,bufferView=view(raw),mimeType='image/png'))
        doc['textures'].append(dict(source=i))
    attrs=dict(POSITION=add(base,3,34962),NORMAL=add(norm,3,34962),TEXCOORD_0=add([(u,1-v) for u,v in uv],2,34962))
    targets=[]
    def delta(p,q):return [tuple(x-y for x,y in zip(a,b)) for a,b in zip(p,q)]
    for p,n,_,_ in poses[1:]:
        targets.append(dict(POSITION=add(delta(p,base),3,34962),NORMAL=add(delta(n,norm),3,34962)))
    primitives=[]
    for i,(name,faces) in enumerate(groups.items()):
        texture=list(images).index(maps[name])
        doc['materials'].append(dict(name=name,doubleSided=True,pbrMetallicRoughness=dict(baseColorTexture=dict(index=texture),metallicFactor=0,roughnessFactor=1)))
        primitives.append(dict(attributes=attrs,indices=add([(x,) for f in faces for x in f],1,34963,True),material=i,targets=targets))
    doc['meshes']=[dict(primitives=primitives,weights=[0,0,0],extras=dict(targetNames=names[1:]))]
    sequence=[0,1,0,2,0,3,0]
    times=add([(i,) for i in range(len(sequence))],1)
    weights=add([(int(k==j),) for k in sequence for j in (1,2,3)],1)
    doc['animations']=[dict(name='Pose check',samplers=[dict(input=times,output=weights,interpolation='LINEAR')],channels=[dict(sampler=0,target=dict(node=0,path='weights'))])]
    doc['buffers']=[dict(byteLength=len(blob))]
    header=json.dumps(doc,separators=(',',':'),allow_nan=False).encode()
    header+=b' '*(-len(header)%4)
    blob.extend(bytes(-len(blob)%4))
    glb=struct.pack('<4sIII4s',b'glTF',2,28+len(header)+len(blob),len(header),b'JSON')+header+struct.pack('<I4s',len(blob),b'BIN\0')+blob
    print('Checking serialized keyframes and continuous edge lengths...')
    magic,version,total,length,tag=struct.unpack_from('<4sIII4s',glb)
    check((magic,version,total,tag)==(b'glTF',2,len(glb),b'JSON'),'GLB header failed')
    parsed=json.loads(glb[20:20+length])
    body=memoryview(glb)[28+length:]
    def block(i):
        v=parsed['bufferViews'][i]
        return body[v['byteOffset']:v['byteOffset']+v['byteLength']]
    def unpack(i):
        a=parsed['accessors'][i]
        fmt={'VEC3':'fff','VEC2':'ff','SCALAR':'H' if a['componentType']==5123 else 'f'}[a['type']]
        result=list(struct.iter_unpack('<'+fmt,block(a['bufferView'])))
        check(len(result)==a['count'],'Accessor count mismatch')
        return result
    for im,raw in zip(parsed['images'],images.values()):check(block(im['bufferView'])==raw,'Map mismatch')
    for pr,faces in zip(parsed['meshes'][0]['primitives'],groups.values()):
        check([x for x, in unpack(pr['indices'])]==[x for f in faces for x in f],'Triangle mismatch')
    check(unpack(weights)==[(int(k==j),) for k in sequence for j in (1,2,3)],'Weight track mismatch')
    edges=sorted({tuple(sorted((f[k],f[k-1]))) for group in groups.values() for f in group for k in range(3)})
    rest=unpack(attrs['POSITION'])
    results=[]
    for idx,t in enumerate(targets,1):
        diff=unpack(t['POSITION'])
        err=max(math.dist([x+y for x,y in zip(p,d)],goal) for p,d,goal in zip(rest,diff,poses[idx][0]))
        check(err<1e-5,'Position roundtrip error')
        lo,hi,bad=1.,1.,0
        for i,j in edges:
            v=[x-y for x,y in zip(rest[i],rest[j])]
            d=[x-y for x,y in zip(diff[i],diff[j])]
            base2=sum(x*x for x in v)
            check(base2>0,'Zero rest edge')
            # Squared length is convex along a linear morph. Check the stationary point and endpoints.
            dd=sum(x*x for x in d)
            fraction=max(0,min(1,-sum(x*y for x,y in zip(v,d))/dd)) if dd else 0
            low=math.sqrt(sum((x+fraction*y)**2 for x,y in zip(v,d))/base2)
            high=max(1,math.sqrt(sum((x+y)**2 for x,y in zip(v,d))/base2))
            lo=min(lo,low)
            hi=max(hi,high)
            bad+=int(low<.5 or high>1.5)
        results.append([names[idx],len(edges),bad,lo,hi,err])
        print(names[idx],bad,'flagged edges')
    report=io.StringIO(newline='')
    writer=csv.writer(report)
    writer.writerow(['Pose','Edges','Flagged','MinRatio','MaxRatio','MaxPositionError'])
    writer.writerows(results)
    status=['V38 static-pose morph preview','Six seconds. Rest to each pose and back, one second per transition.',
            'Linear vertex interpolation with normal deltas. No skeleton or original motion data.',
            'Edge limits 0.5 to 1.5 across each full transition. Self-intersections and surface flips are not assessed.',
            'OBJ V coordinates flipped for glTF. Candidate textures use opaque double-sided materials.',
            'Flagged edge/pose pairs = '+str(sum(r[2] for r in results))]
    stamp=datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    model=source.parent/('V38_PosePreview_'+stamp+'.glb')
    archive=source.parent/('V38_Diagnostics_'+stamp+'.zip')
    with model.open('xb') as f:f.write(glb)
    check(model.read_bytes()==glb,'Output readback failed')
    with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED) as out:
        out.writestr('V38_Status.txt','\n'.join(status))
        out.writestr('V38_Transitions.csv',report.getvalue())
        out.writestr('V38_Structure.json',json.dumps(parsed,indent=2))
    with zipfile.ZipFile(archive) as out:check(out.testzip() is None,'ZIP check failed')
    print('Preview',model)
    print('Report',archive)

if __name__=='__main__':
    try:
        arg=os.getenv('ZIP38')
        if not arg:
            files=list(Path(os.environ['BAT38']).resolve().parent.glob('V37_Models*.zip'))
            arg=str(files[0]) if len(files)==1 else input('Drag the V37 Models ZIP here and press Enter > ').strip().strip('"')
        build(Path(arg).resolve())
    except Exception as exc:
        print('ERROR',type(exc).__name__,exc)
        sys.exit(1)
