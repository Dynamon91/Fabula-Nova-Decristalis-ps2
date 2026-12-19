@echo off
setlocal DisableDelayedExpansion
set "BAT39=%~f0"
set "ZIP39=%~1"
echo V39 - Compact GLB preview
py -3 -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto fallback
set "RUN39=py -3"
goto run
:fallback
set "RUN39=python"
:run
%RUN39% -c "import os;p=os.environ['BAT39'];exec(compile(open(p,encoding='utf-8-sig').read().split('\n# PY39\n',1)[1],p,'exec'))"
set "RC39=%errorlevel%"
if not "%RC39%"=="0" echo Check the error above. Python 3.8 or newer and the V38 preview GLB are required.
pause
exit /b %RC39%
# PY39
import copy,csv,io,json,os,struct,sys,zipfile,zlib
from datetime import datetime
from pathlib import Path

def check(ok,msg):
    if not ok: raise ValueError(msg)

def png(data):
    check(data[:8]==b'\x89PNG\r\n\x1a\n','PNG signature')
    offset=8
    compressed=bytearray()
    w=h=0
    while offset<len(data):
        size,kind=struct.unpack_from('>I4s',data,offset)
        end=offset+8+size
        check(end+4<=len(data) and zlib.crc32(data[offset+4:end])==struct.unpack_from('>I',data,end)[0],'PNG checksum')
        part=data[offset+8:end]
        offset=end+4
        if kind==b'IHDR':
            w,h,bits,fmt,comp,flt,interlace=struct.unpack('>IIBBBBB',part)
            check(0<w<=2048 and 0<h<=2048 and (bits,fmt,comp,flt,interlace)==(8,6,0,0,0),'Expected V38 RGBA8 PNG')
        if kind==b'IDAT':compressed.extend(part)
        if kind==b'IEND':break
    check(w and kind==b'IEND','Incomplete PNG')
    stride=w*4
    expected=(stride+1)*h
    decoder=zlib.decompressobj()
    raw=decoder.decompress(compressed,expected+1)
    check(decoder.eof and len(raw)==expected,'PNG decompression error')
    rows=[]
    prev=bytearray(stride)
    for off in range(0,expected,stride+1):
        f=raw[off]
        row=bytearray(raw[off+1:off+stride+1])
        check(f<=4,'Unknown PNG filter')
        if f:
            for j in range(stride):
                a=row[j-4] if j>=4 else 0
                b=prev[j]
                if f==1:v=a
                elif f==2:v=b
                elif f==3:v=(a+b)//2
                else:
                    c=prev[j-4] if j>=4 else 0
                    pa,pb,pc=abs(b-c),abs(a-c),abs(a+b-2*c)
                    v=a if pa<=pb and pa<=pc else b if pb<=pc else c
                row[j]=(row[j]+v)&255
        rows.append(row)
        prev=row
    return w,h,rows

def resize(data):
    w,h,rows=png(data)
    scale=1
    while max(w,h)>256*scale:scale*=2
    check(w%scale==h%scale==0,'Unsupported dimensions')
    if scale==1:return data,(w,h,w,h)
    width,height=w//scale,h//scale
    # Box filter RGB in linear light. V38 materials are opaque.
    linear=[v/3294.6 if v<=10 else ((v/255+.055)/1.055)**2.4 for v in range(256)]
    def encode(v):
        return round(255*(12.92*v if v<=.0031308 else 1.055*v**(1/2.4)-.055))
    raw=bytearray()
    area=scale*scale
    for y in range(0,h,scale):
        raw.append(0)
        for x in range(0,w*4,4*scale):
            r=g=b=0.
            a=0
            for row in rows[y:y+scale]:
                for j in range(x,x+scale*4,4):
                    r+=linear[row[j]]
                    g+=linear[row[j+1]]
                    b+=linear[row[j+2]]
                    a+=row[j+3]
            raw.extend((encode(r/area),encode(g/area),encode(b/area),round(a/area)))
    def chunk(tag,body):
        return struct.pack('>I',len(body))+tag+body+struct.pack('>I',zlib.crc32(tag+body))
    result=data[:8]+chunk(b'IHDR',struct.pack('>IIBBBBB',width,height,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(raw,9))+chunk(b'IEND',b'')
    return result,(w,h,width,height)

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
    check(path.suffix.lower()=='.glb' and path.stat().st_size<=64000000,'Select the V38 preview GLB')
    doc,blocks=parse(path.read_bytes())
    original=blocks.copy()
    check(doc['asset'].get('generator')=='V38 Pose Preview' and len(doc['meshes'])==1,'Use the original V38 PosePreview GLB')
    mesh=doc['meshes'][0]
    prim=mesh['primitives']
    check(len(prim)==10 and len(doc['images'])==6 and len(doc['accessors'])==21 and len(blocks)==27,'Unexpected V38 layout')
    check([a['bufferView'] for a in doc['accessors']]==list(range(6,27)) and [i['bufferView'] for i in doc['images']]==list(range(6)),'Unexpected V38 buffer order')
    check(all(p['attributes']==prim[0]['attributes'] and p['targets']==prim[0]['targets'] and p.get('mode',4)==4 and p['indices']==9+i for i,p in enumerate(prim)),'Incompatible primitives')
    groups={}
    mats=[]
    source_indices=[]
    for p in prim:
        mat=doc['materials'][p['material']]
        check(mat.get('alphaMode','OPAQUE')=='OPAQUE','Transparent materials require separate processing')
        key=json.dumps({k:v for k,v in mat.items() if k!='name'},sort_keys=True)
        if key not in groups:
            groups[key]=bytearray()
            mats.append(dict(mat,name='Batch_'+str(len(mats))))
        acc=doc['accessors'][p['indices']]
        chunk=blocks[acc['bufferView']]
        check(acc['componentType']==5123 and len(chunk)==2*acc['count'] and len(chunk)%6==0,'Invalid triangle index buffer')
        groups[key].extend(chunk)
        source_indices.append((mat['name'],list(groups).index(key),len(chunk)//6))
    report=[]
    for i,im in enumerate(doc['images']):
        print('Processing',im['name'],flush=True)
        blocks[i],dims=resize(blocks[i])
        w,h,u,v=dims
        report.append([im['name'],w,h,u,v,w*h*4,u*v*4])
    oldsize=sum(r[5] for r in report)
    newsize=sum(r[6] for r in report)
    views=doc['bufferViews']
    access=doc['accessors']
    doc['materials']=mats
    doc['bufferViews']=views[:15]
    doc['accessors']=access[:9]
    blocks=blocks[:15]
    mesh['primitives']=[]
    for i,data in enumerate(groups.values()):
        idx=[v for v, in struct.iter_unpack('<H',data)]
        check(max(idx)<access[0]['count'],'Vertex index out of bounds')
        mesh['primitives'].append(dict(prim[0],material=i,indices=9+i))
        doc['accessors'].append(dict(access[9],bufferView=len(blocks),count=len(idx),min=[min(idx)],max=[max(idx)]))
        doc['bufferViews'].append(dict(buffer=0,target=34963))
        blocks.append(bytes(data))
    sampler,=doc['animations'][0]['samplers']
    check((sampler['input'],sampler['output'])==(19,20),'Unexpected animation layout')
    for key,index in [('input',19),('output',20)]:
        sampler[key]=len(doc['accessors'])
        doc['accessors'].append(dict(access[index],bufferView=len(blocks)))
        doc['bufferViews'].append(dict(buffer=0))
        blocks.append(original[6+index])
    output=pack(doc,blocks)
    saved,raw=parse(output)
    check(saved==doc and raw[6:15]==original[6:15] and raw[-2:]==original[-2:],'Geometry or animation changed')
    check(raw[15:-2]==list(groups.values()),'Index stream mismatch')
    for i,r in enumerate(report):
        check(png(raw[i])[:2]==tuple(r[3:5]),'Output texture verification failed')
    stamp=datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    model=path.parent/('V39_Compact_'+stamp+'.glb')
    archive=path.parent/('V39_Diagnostics_'+stamp+'.zip')
    summary=dict(source_bytes=path.stat().st_size,output_bytes=len(output),original_batches=len(prim),compact_batches=len(groups),
        triangles=sum(r[2] for r in source_indices),original_rgba8_bytes=oldsize,compact_rgba8_bytes=newsize,
        texture_savings_percent=round(100*(1-newsize/oldsize),2),base_attribute_bytes=sum(map(len,raw[6:9])),
        morph_delta_bytes=sum(map(len,raw[9:15])),index_bytes=sum(map(len,raw[15:-2])),animation_track_bytes=sum(map(len,raw[-2:])))
    summary['combined_payload_bytes']=newsize+sum(summary[k] for k in ('base_attribute_bytes','morph_delta_bytes','index_bytes','animation_track_bytes'))
    with model.open('xb') as f:f.write(output)
    check(model.read_bytes()==output,'Model output verification failed')
    with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED) as z:
        z.writestr('V39_Memory.json',json.dumps(summary,indent=2))
        z.writestr('V39_Status.txt','Static byte counts assume one copy of each shared buffer and base-level RGBA8 images. Excludes mipmaps, alignment, allocator overhead, working copies and runtime duplication. No hardware test. Geometry, morph deltas and animation track bytes preserved. Smaller textures may lose detail.')
        for name,header,rows in [('Textures','Map Width Height NewWidth NewHeight RGBA8Bytes NewRGBA8Bytes',report),('Batches','OriginalMaterial BatchIndex Triangles',source_indices)]:
            s=io.StringIO(newline='')
            writer=csv.writer(s)
            writer.writerow(header.split())
            writer.writerows(rows)
            z.writestr('V39_'+name+'.csv',s.getvalue())
    with zipfile.ZipFile(archive) as z:check(z.testzip() is None,'ZIP verification failed')
    print(json.dumps(summary,indent=2))
    print('Saved',model,archive,sep='\n')

if __name__=='__main__':
    try:
        arg=os.getenv('ZIP39')
        if not arg:
            files=list(Path(os.environ['BAT39']).resolve().parent.glob('V38_PosePreview*.glb'))
            arg=str(files[0]) if len(files)==1 else input('Drag your V38 PosePreview GLB here and press Enter > ').strip().strip('"')
        run(Path(arg).resolve())
    except Exception as exc:
        print('ERROR',type(exc).__name__,exc)
        sys.exit(1)
