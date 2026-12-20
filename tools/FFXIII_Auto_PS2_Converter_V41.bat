@echo off
setlocal DisableDelayedExpansion
set "BAT41=%~f0"
set "ZIP41=%~1"
echo V41 - 16-bit geometry export
py -3 -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto fallback
set "RUN41=py -3"
goto run
:fallback
set "RUN41=python"
:run
%RUN41% -c "import os;p=os.environ['BAT41'];exec(compile(open(p,encoding='utf-8-sig').read().split('\n# PY41\n',1)[1],p,'exec'))"
set "RC41=%errorlevel%"
if not "%RC41%"=="0" echo Check the error above. Python 3.8 or newer and the V40 sparse GLB are required.
pause
exit /b %RC41%
# PY41
import copy,csv,io,json,os,struct,sys,zipfile,zlib
from datetime import datetime
from pathlib import Path

def check(ok,msg):
    if not ok: raise ValueError(msg)

def parse(b):
    magic,version,total,n,tag=struct.unpack_from('<4sIII4s',b)
    check((magic,version,total,tag)==(b'glTF',2,len(b),b'JSON'),'Invalid GLB header')
    doc=json.loads(b[20:20+n])
    size,tag=struct.unpack_from('<I4s',b,20+n)
    check(tag==b'BIN\0' and size+n+28==total and len(doc['buffers'])==1,'Invalid GLB buffer')
    blocks=[]
    for v in doc['bufferViews']:
        start=v.get('byteOffset',0)
        end=start+v['byteLength']
        check(0<=start<end<=size and v['buffer']==0 ,'Invalid buffer view')
        blocks.append(b[28+n+start:28+n+end])
    return doc,blocks

def pack(doc,blocks):
    body=bytearray()
    for v,raw in zip(doc['bufferViews'],blocks):
        body.extend(bytes(-len(body)%4))
        v.update(byteOffset=len(body),byteLength=len(raw))
        body.extend(raw)
    doc['buffers']=[dict(byteLength=len(body))]
    body.extend(bytes(-len(body)%4))
    header=json.dumps(doc,allow_nan=False,separators=(',',':')).encode()
    header+=b' '*(-len(header)%4)
    return struct.pack('<4sIII4s',b'glTF',2,28+len(header)+len(body),len(header),b'JSON')+header+struct.pack('<I4s',len(body),b'BIN\0')+body
import math

def sub(a,b):
    return tuple(x-y for x,y in zip(a,b))

def cross(a,b):
    x,y,z=a
    u,v,w=b
    return y*w-z*v,z*u-x*w,x*v-y*u

def face(p,t):
    i,j,k=t
    return cross(sub(p[j],p[i]),sub(p[k],p[i]))

def run(path):
    check(path.suffix.lower()=='.glb' and path.stat().st_size<64000000,'Choose a V40 Sparse GLB')
    doc,blocks=parse(path.read_bytes())
    original=blocks.copy()
    acc=doc['accessors']
    check(doc['asset']['generator']=='V40 Sparse Preview' and len(blocks)==29 and len(acc)==17,'Expected V40 Sparse Preview')
    check(all('byteStride' not in v for v in doc['bufferViews']),'Unexpected input layout')
    count=acc[0]['count']
    check(0<count<=65535,'Vertex count out of range')
    compatible=copy.deepcopy(doc)
    base=[]
    for i in (0,1):
        a=acc[i]
        check(a['componentType']==5126 and a['type']=='VEC3' and a['count']==count and a['bufferView']==6+i and len(blocks[6+i])==count*12,'Unexpected float stream')
        floats=list(struct.iter_unpack('<fff',blocks[6+i]))
        check(all(-1<=v<=1 for row in floats for v in row),'Coordinate outside signed normalized range')
        base.append(floats)
        values=[tuple(round(v*32767) for v in row) for row in floats]
        blocks[6+i]=b''.join(struct.pack('<hhhxx',*row) for row in values)
        doc['bufferViews'][6+i]['byteStride']=8
        a.update(componentType=5122,normalized=True,min=list(map(min,zip(*values))),max=list(map(max,zip(*values))))
    doc['asset']['generator']='V41 Quantized Preview'
    doc['extensionsUsed']=['KHR_mesh_quantization']
    doc['extensionsRequired']=['KHR_mesh_quantization']
    output=pack(doc,blocks)
    saved,raw=parse(output)
    check(doc==saved and raw[:6]==original[:6] and raw[8:]==original[8:],'Non-geometry data changed')
    p,n=[[(x/32767,y/32767,z/32767) for x,y,z in struct.iter_unpack('<hhhxx',raw[i])] for i in (6,7)]
    pe=max(map(math.dist,p,base[0]))
    ne=max(map(math.dist,n,base[1]))
    check(max(pe,ne)<=math.sqrt(3)/65534+1e-10,'Quantization bound exceeded')
    triangles=[]
    for a in acc[9:15]:
        buf=raw[a['bufferView']]
        check(a['componentType']==5123 and len(buf)==a['count']*2,'Invalid indices')
        triangles.extend(struct.iter_unpack('<HHH',buf))
    check(triangles and all(max(t)<count and len(set(t))==3 for t in triangles),'Triangle bounds')
    edges=sorted({tuple(sorted((t[k],t[k-1]))) for t in triangles for k in range(3)})
    def expand(a):
        s=a['sparse']
        idx=raw[s['indices']['bufferView']]
        val=raw[s['values']['bufferView']]
        check(s['indices']['componentType']==5123 and len(idx)==2*s['count'] and len(val)==12*s['count'] and a['count']==count,'Sparse array mismatch')
        result=[(0.,0.,0.)]*count
        last=-1
        for (i,),v in zip(struct.iter_unpack('<H',idx),struct.iter_unpack('<fff',val)):
            check(last<i<count and all(map(math.isfinite,v)),'Invalid morph entry')
            result[i]=v
            last=i
        return result
    checks=[]
    for k,name in enumerate(['Rest','LeftLeg','RightLeg','LeftShoulder']):
        print('Checking',name,flush=True)
        delta=expand(acc[2*k+1]) if k else [(0.,0.,0.)]*count
        def pose(points):
            return [(x+u,y+v,z+w) for (x,y,z),(u,v,w) in zip(points,delta)]
        before,after=pose(base[0]),pose(p)
        flipped=0
        for t in triangles:
            a,b=face(before,t),face(after,t)
            if sum(x*y for x,y in zip(a,b))<=0:flipped+=1
        low=high=1.
        for i,j in edges:
            v=sub(p[i],p[j])
            d=sub(delta[i],delta[j])
            length=math.hypot(*v)
            check(length>0,'Collapsed edge')
            dd=sum(x*x for x in d)
            time=max(0,min(1,-sum(x*y for x,y in zip(v,d))/dd)) if dd else 0
            low=min(low,math.hypot(*(x+y*time for x,y in zip(v,d)))/length)
            high=max(high,math.dist(after[i],after[j])/length)
        print('Flips or collapses',flipped,'ratio range',low,high)
        check(flipped==0 and low>=.5 and high<=1.5,'Geometry regression in '+name)
        checks.append([name,len(edges),low,high,flipped])
    textures=sum(4*math.prod(struct.unpack_from('>II',b,16)) for b in raw[:6])
    packed=sum(map(len,raw[6:]))+textures
    expanded=packed-16*count+24*count+4*count-sum(map(len,raw[9:21]))+6*12*count
    preview_blocks=raw.copy()
    for i,points in enumerate((p,n)):
        preview_blocks[6+i]=b''.join(struct.pack('<fff',*pt) for pt in points)
        cols=list(zip(*struct.iter_unpack('<fff',preview_blocks[6+i])))
        compatible['accessors'][i].update(min=list(map(min,cols)),max=list(map(max,cols)))
    compatible['asset']['generator']='V41 Decoded Preview'
    preview_data=pack(compatible,preview_blocks)
    check(parse(preview_data)[1]==preview_blocks,'Decoded preview mismatch')
    stats=dict(preview_bytes=len(preview_data),input_bytes=path.stat().st_size,output_bytes=len(output),vertices=count,triangles=len(triangles),
        position_normal_bytes_before=count*24,position_normal_bytes_after=count*16,
        max_position_error=pe,max_normal_vector_error=ne,rgba8_base_texture_bytes=textures,
        packed_payload_bytes=packed,expanded_float_payload_bytes=expanded)
    stamp=datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    model=path.parent/('V41_Quantized_'+stamp+'.glb')
    preview=path.parent/('V41_Preview_'+stamp+'.glb')
    archive=path.parent/('V41_Diagnostics_'+stamp+'.zip')
    with model.open('xb') as f:f.write(output)
    check(model.read_bytes()==output,'GLB readback failed')
    with preview.open('xb') as f:f.write(preview_data)
    check(preview.read_bytes()==preview_data,'Preview readback failed')
    with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED) as z:
        z.writestr('V41_Metrics.json',json.dumps(stats,indent=2))
        z.writestr('V41_Status.txt','The Quantized GLB requires KHR_mesh_quantization. Use the Preview GLB for Godot. It contains the same decoded values in float format. Positions and normals use signed normalized 16-bit triples with two alignment bytes. Face checks compare orientation at four key poses. Edge bounds cover each linear rest-to-pose transition. No collision checks. Payload estimates include one RGBA8 copy of base-level textures. Expanded assumes float positions, normals, UVs and six dense morph channels. Excludes staging, duplicate buffers, runtime overhead and mipmaps. No console measurement.')
        table=io.StringIO(newline='')
        writer=csv.writer(table)
        writer.writerow(['Pose','Edges','MinRatio','MaxRatio','KeyPoseFlipsOrCollapses'])
        writer.writerows(checks)
        z.writestr('V41_Precision.csv',table.getvalue())
    with zipfile.ZipFile(archive) as z:check(z.testzip() is None,'ZIP verification failed')
    print(json.dumps(stats,indent=2))
    print('Saved',model,preview,archive,sep='\n')

if __name__=='__main__':
    try:
        arg=os.getenv('ZIP41')
        if not arg:
            files=list(Path(os.environ['BAT41']).resolve().parent.glob('V40_Sparse*.glb'))
            arg=str(files[0]) if len(files)==1 else input('Drag the V40 Sparse GLB here and press Enter > ').strip().strip('"')
        run(Path(arg).resolve())
    except Exception as exc:
        print('ERROR',type(exc).__name__,exc)
        sys.exit(1)
