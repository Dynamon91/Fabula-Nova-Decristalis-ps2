@echo off
setlocal DisableDelayedExpansion
set "BAT40=%~f0"
set "ZIP40=%~1"
echo V40 - Sparse motion and compact UV export
py -3 -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto fallback
set "RUN40=py -3"
goto run
:fallback
set "RUN40=python"
:run
%RUN40% -c "import os;p=os.environ['BAT40'];exec(compile(open(p,encoding='utf-8-sig').read().split('\n# PY40\n',1)[1],p,'exec'))"
set "RC40=%errorlevel%"
if not "%RC40%"=="0" echo Check the error above. Python 3.8 or newer and the V39 compact GLB are required.
pause
exit /b %RC40%
# PY40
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
        check(0<=start<end<=size and v['buffer']==0 and 'byteStride' not in v,'Invalid buffer view')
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

def run(path):
    check(path.suffix.lower()=='.glb' and path.stat().st_size<64000000,'Select the V39 compact GLB')
    doc,old=parse(path.read_bytes())
    original=copy.deepcopy(doc)
    acc=doc['accessors']
    prim=doc['meshes'][0]['primitives']
    check(len(old)==23 and len(acc)==17 and len(prim)==6 and len(doc['images'])==6,'Expected V39 compact layout')
    check([a['bufferView'] for a in acc]==list(range(6,23)) and all('sparse' not in a and not a.get('byteOffset') for a in acc),'Unsupported accessor layout')
    check([i['bufferView'] for i in doc['images']]==list(range(6)) and len(doc['meshes'])==1,'Unsupported image or mesh layout')
    targets=[dict(POSITION=i,NORMAL=i+1) for i in (3,5,7)]
    check(all(p['attributes']==dict(POSITION=0,NORMAL=1,TEXCOORD_0=2) and p['targets']==targets and p['indices']==9+i for i,p in enumerate(prim)),'Expected V39 morphs and geometry')
    count=acc[0]['count']
    check(0<count<=65535,'Vertex count outside supported range')
    for i,a in enumerate(acc[:9]):
        check(a['componentType']==5126 and a['count']==count and a['type']==('VEC2' if i==2 else 'VEC3') and len(old[6+i])==count*(8 if i==2 else 12),'Unexpected vertex data')
    for a in acc[9:15]:
        raw=old[a['bufferView']]
        check(a['componentType']==5123 and len(raw)==2*a['count'] and len(raw)%6==0 and max(x for x, in struct.iter_unpack('<H',raw))<count,'Invalid indices')
    dim=max(max(struct.unpack_from('>II',b,16)) for b in old[:6])
    check(0<dim<=256,'Unexpected V39 texture resolution')
    uv=list(struct.iter_unpack('<ff',old[8]))
    check(all(0<=x<=1 for pair in uv for x in pair),'UVs outside unit interval')
    blocks=old[:9]
    blocks[8]=b''.join(struct.pack('<HH',round(u*65535),round(v*65535)) for u,v in uv)
    acc[2].update(componentType=5123,normalized=True)
    for k in ('min','max'):acc[2].pop(k,None)
    doc['bufferViews']=doc['bufferViews'][:9]
    def append(raw,target=None):
        view=dict(buffer=0)
        if target:view['target']=target
        doc['bufferViews'].append(view)
        blocks.append(raw)
        return len(blocks)-1
    stats=[]
    for i in range(3,9):
        a=acc[i]
        raw=old[6+i]
        ids=[j for j in range(count) if raw[12*j:12*j+12]!=bytes(12)]
        check(0<len(ids)<count and len(ids)*14<len(raw),'No sparse savings for input channel')
        indices=struct.pack('<%dH'%len(ids),*ids)
        values=b''.join(raw[12*j:12*j+12] for j in ids)
        del a['bufferView']
        a['sparse']=dict(count=len(ids),indices=dict(bufferView=append(indices),componentType=5123),values=dict(bufferView=append(values)))
        stats.append([i,'Position' if i%2 else 'Normal',count,len(ids),len(raw),len(values)+len(indices)])
    for i in range(9,17):
        acc[i]['bufferView']=append(old[6+i],34963 if i<15 else None)
    doc['asset']['generator']='V40 Sparse Preview'
    output=pack(doc,blocks)
    saved,raw=parse(output)
    check(saved==doc and raw[:8]==old[:8] and raw[-8:]==old[-8:],'Texture, geometry, index or timing mismatch')
    check(saved['animations']==original['animations'] and saved['meshes']==original['meshes'],'Animation or mesh structure changed')
    errors=[abs(a-b/65535) for pair,q in zip(uv,struct.iter_unpack('<HH',raw[8])) for a,b in zip(pair,q)]
    check(len(errors)==count*2 and max(errors)<=.500001/65535,'UV error exceeds half a quantization step')
    for i in range(3,9):
        s=saved['accessors'][i]['sparse']
        idx=raw[s['indices']['bufferView']]
        val=raw[s['values']['bufferView']]
        check(len(idx)==2*s['count'] and len(val)==12*s['count'],'Sparse size mismatch')
        decoded=bytearray(12*count)
        last=-1
        for j,(k,) in enumerate(struct.iter_unpack('<H',idx)):
            check(last<k<count,'Sparse index order')
            decoded[12*k:12*k+12]=val[12*j:12*j+12]
            last=k
        check(decoded==old[6+i],'Morph roundtrip mismatch')
    before=sum(r[4] for r in stats)
    after=sum(r[5] for r in stats)
    size=path.stat().st_size
    metrics=dict(input_bytes=size,output_bytes=len(output),file_savings_percent=round(100*(1-len(output)/size),2),
        vertices=count,triangles=sum(a['count'] for a in acc[9:15])//3,
        dense_morph_bytes=before,sparse_morph_bytes=after,morph_savings_percent=round(100*(1-after/before),2),
        original_uv_bytes=len(old[8]),packed_uv_bytes=len(raw[8]),max_uv_component_error=max(errors),
        max_texel_shift_per_axis=max(errors)*dim,morph_arrays_verified=6)
    stamp=datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    model=path.parent/('V40_Sparse_'+stamp+'.glb')
    archive=path.parent/('V40_Diagnostics_'+stamp+'.zip')
    with model.open('xb') as f:f.write(output)
    check(model.read_bytes()==output,'Model readback failed')
    with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED) as z:
        z.writestr('V40_Sizes.json',json.dumps(metrics,indent=2))
        z.writestr('V40_Status.txt','Six morph channels reconstructed byte for byte. UVs stored as normalized unsigned 16-bit values. Positions, base normals, textures, indices and animation keys are unchanged. Sizes describe storage only. A loader may expand sparse data in RAM. No PS2 runtime test.')
        table=io.StringIO(newline='')
        writer=csv.writer(table)
        writer.writerow(['Accessor','Channel','Vertices','StoredRows','DenseBytes','SparseBytes'])
        writer.writerows(stats)
        z.writestr('V40_Channels.csv',table.getvalue())
    with zipfile.ZipFile(archive) as z:check(z.testzip() is None,'ZIP verification failed')
    print(json.dumps(metrics,indent=2))
    print('Saved',model,archive,sep='\n')

if __name__=='__main__':
    try:
        arg=os.getenv('ZIP40')
        if not arg:
            files=list(Path(os.environ['BAT40']).resolve().parent.glob('V39_Compact*.glb'))
            arg=str(files[0]) if len(files)==1 else input('Drag the V39 Compact GLB here and press Enter > ').strip().strip('"')
        run(Path(arg).resolve())
    except Exception as exc:
        print('ERROR',type(exc).__name__,exc)
        sys.exit(1)
