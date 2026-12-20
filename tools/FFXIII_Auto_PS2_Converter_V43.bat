@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "V43_SELF=%~f0"
set "V43_INPUT=%~1"
echo V43 - Local batch loader and diagnostics
py -3 -I -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto python
set "V43_RUN=py -3"
goto run
:python
python -I -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto missing
set "V43_RUN=python"
:run
%V43_RUN% -I -c "import os;p=os.environ['V43_SELF'];s=open(p,encoding='utf-8-sig').read().split('\n# PY43\n',1)[1];exec(compile(s,p,'exec'))"
set "V43_RC=%errorlevel%"
if not "%V43_RC%"=="0" pause
exit /b %V43_RC%
:missing
echo [ERROR] Install Python 3.8 or newer with the Python launcher, then run again.
pause
exit /b 1
# PY43
"""Build a local, seekable stream from V42. Python standard library only."""
import hashlib
import json
import math
import os
from pathlib import Path
import re
import struct
import sys
import tempfile
from datetime import datetime
import zipfile
import zlib

# All integers are little-endian. Directory entries and file header are 32 bytes.
# Header: magic, version, records, images, batches, vertices, triangles, directory CRC.
# Entry: kind, id, offset, length, payload CRC, three kind-specific integers.
# TEX0: width, height, channels. Raw RGBA8 rows, top to bottom.
# KEY0: key count, target count, stride. Each key is f32 time + three f32 weights.
# GEO0: texture id, vertex count N, triangle count T. Six u64 presence masks,
# N interleaved <6h2H vertices (position/normal SNORM16 and UV UNORM16),
# 3*T local u8 indices, zero padding to 16, then 6 sparse float3 streams.
# Channel order is position, normal for each of three targets. Values are in
# ascending local vertex order for the bits set in the corresponding mask.
ROW = struct.Struct('<4s7I')
VERTEX = struct.Struct('<6h2H')
FLOAT3 = struct.Struct('<3f')
MASKS = struct.Struct('<6Q')
SHA = lambda blob: hashlib.sha256(blob).hexdigest()

class Issue(Exception):
    pass

def check(ok, msg):
    if not ok:
        raise Issue(msg)

def progress(n, message):
    print('[%s%s] %3d%% %s' % ('#'*(n//5), '-'*(20-n//5), n, message), flush=True)

def aligned(n):
    return (n+15) & ~15

def newest(paths):
    return max(paths, key=lambda p:(p.stat().st_mtime_ns,str(p)),default=None)

def locate(folder):
    raw=os.environ.get('V43_INPUT','').strip().strip('"')
    if raw:
        path=Path(raw).resolve()
        if path.is_file():
            check(not path.name.lower().startswith('v42_diagnostics'), 'Use V42_Local_*.zip, not the small report.')
            return path
        check(path.is_dir(),'The supplied file or folder was not found.')
        roots=[path]
    else:
        roots=[folder]
        if folder.name.lower()=='share_reports':
            roots.append(folder.parent)
        homes=[Path.home()]+[Path(os.environ[k]) for k in ('OneDrive','OneDriveConsumer','OneDriveCommercial') if os.environ.get(k)]
        for home in homes:
            roots.extend([home/'Downloads',home/'Desktop',home/'Documents',home])
        roots.append(Path(tempfile.gettempdir()))
    # Prefer the directory containing the BAT. Never scan an entire drive.
    for root in dict.fromkeys(roots):
        try:
            candidates=[p for d in (root,root/'V42_Output') for p in d.glob('V42_Local_*.zip') if p.is_file()]
            selected=newest(candidates)
            if selected:
                return selected
        except OSError:
            continue
    raise Issue('No V42 local package. Place this BAT inside V42_Output or drop V42_Local_*.zip onto it.')

def check_receipt(folder,model_hash,table_hash):
    reports=folder/'Share_Reports'
    if reports.is_dir():
        for path in sorted(reports.glob('V42_Diagnostics_*.zip'),reverse=True)[:50]:
            try:
                if path.stat().st_size>131072:continue
                with zipfile.ZipFile(path) as z:
                    if z.getinfo('V42_Report.json').file_size>65536:continue
                    r=json.loads(z.read('V42_Report.json'))
            except (OSError,ValueError,RuntimeError,zipfile.BadZipFile,KeyError,zlib.error):
                continue
            if isinstance(r,dict) and r.get('result')=='PASS' and r.get('version')==42 and r.get('model_sha256')==model_hash:
                check(r.get('batch_sha256')==table_hash,'Batch checksum differs from the matching V42 report.')
                return 'matched'
    return 'no matching report found'

def load_package(path,report):
    check(0<path.stat().st_size<=32000000,'Unexpected V42 package size.')
    with zipfile.ZipFile(path) as z:
        check(sorted(z.namelist())==['batches.bin','model.glb'],'Expected the two entries of a V42 local package.')
        for name,limit in [('model.glb',16000000),('batches.bin',4000000)]:
            check(0<z.getinfo(name).file_size<=limit,'V42 entry size outside supported range.')
        model=z.read('model.glb')
        table=z.read('batches.bin')
    mh,bh=SHA(model),SHA(table)
    report.update(model_sha256=mh,batch_sha256=bh)
    match=re.fullmatch(r'V42_Local_([a-f0-9]{16})(?: *\(\d+\))?\.zip',path.name,re.I)
    if match:
        check(mh.startswith(match[1].lower()),'Model checksum differs from the V42 filename.')
    report['v42_receipt']=check_receipt(path.parent,mh,bh)
    return model,table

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
            check(0<w<=256 and 0<h<=256 and (bits,fmt,comp,flt,interlace)==(8,6,0,0,0),'Expected RGBA8 PNG')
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


def source_model(model):
    magic,version,total,length,tag=struct.unpack_from('<4sIII4s',model)
    check((magic,version,total,tag)==(b'glTF',2,len(model),b'JSON') and 0<length<1000000,'Invalid model header.')
    d=json.loads(model[20:20+length])
    size,tag=struct.unpack_from('<I4s',model,20+length)
    body=model[28+length:]
    check(tag==b'BIN\0' and size==len(body) and d['asset']['generator']=='V41 Quantized Preview','Expected a V41 quantized model inside the V42 ZIP.')
    check(len(d['buffers'])==1 and len(d['meshes'])==1 and d['nodes']==[{'mesh':0,'name':'Pose preview'}],'Unsupported mesh transforms or external buffers.')
    a=d['accessors']
    count=a[0]['count']
    check(len(a)==17 and 0<count<=65535 and len(d['images'])==len(d['textures'])==len(d['materials'])==6,'Unexpected V42 model layout.')
    def block(index,stride=None):
        check(isinstance(index,int) and 0<=index<len(d['bufferViews']),'Invalid buffer reference.')
        view=d['bufferViews'][index]
        off=view.get('byteOffset',0)
        end=off+view['byteLength']
        check(view['buffer']==0 and 0<=off<end<=size and view.get('byteStride')==stride,'Invalid view extent or stride.')
        return body[off:end]
    def stream(index,fmt,kind,width,n,normalized=False,stride=None):
        attr=a[index]
        check(attr['componentType']==fmt and attr['type']==kind and attr['count']==n and attr.get('byteOffset',0)==0 and attr.get('normalized',False)==normalized and 'sparse' not in attr,'Unexpected attribute encoding.')
        raw=block(attr['bufferView'],stride)
        check(len(raw)==n*width,'Stream length mismatch.')
        return raw
    positions=stream(0,5122,'VEC3',8,count,True,8)
    normals=stream(1,5122,'VEC3',8,count,True,8)
    uv=stream(2,5123,'VEC2',4,count,True)
    vertices=[positions[i*8:i*8+6]+normals[i*8:i*8+6]+uv[i*4:i*4+4] for i in range(count)]
    morphs=[]
    for attr in a[3:9]:
        s=attr['sparse']
        check(attr['type']=='VEC3' and attr['componentType']==5126 and attr['count']==count and 'bufferView' not in attr and not attr.get('normalized') and s['indices']['componentType']==5123,'Unsupported morph encoding.')
        check(all(s[k].get('byteOffset',0)==0 for k in ('indices','values')),'Unexpected sparse offset.')
        ids=block(s['indices']['bufferView'])
        values=block(s['values']['bufferView'])
        check(0<s['count']<=count and len(ids)==2*s['count'] and len(values)==12*s['count'],'Sparse size mismatch.')
        channel={}
        last=-1
        for j,(i,) in enumerate(struct.iter_unpack('<H',ids)):
            v=values[12*j:12*j+12]
            check(last<i<count and all(math.isfinite(x) for x in FLOAT3.unpack(v)),'Invalid sparse entry.')
            channel[i]=v
            last=i
        morphs.append(channel)
    anim,=d['animations']
    sm,=anim['samplers']
    check(sm==dict(input=15,output=16,interpolation='LINEAR') and anim['channels']==[dict(sampler=0,target=dict(node=0,path='weights'))],'Unsupported animation track.')
    times=stream(15,5126,'SCALAR',4,7)
    weights=stream(16,5126,'SCALAR',4,21)
    keys=b''.join(times[i*4:i*4+4]+weights[i*12:i*12+12] for i in range(7))
    for i,pose in enumerate((0,1,0,2,0,3,0)):
        check(struct.unpack_from('<4f',keys,i*16)==(i,int(pose==1),int(pose==2),int(pose==3)),'Unexpected pose keys.')
    images=[]
    for im in d['images']:
        check(im['mimeType']=='image/png','Expected embedded PNG.')
        w,h,rows=png(block(im['bufferView']))
        images.append((w,h,b''.join(rows)))
    mesh=d['meshes'][0]
    prim=mesh['primitives']
    check(len(prim)==6 and mesh['weights']==[0,0,0],'Unexpected material or weight layout.')
    targets=[dict(POSITION=i,NORMAL=i+1) for i in (3,5,7)]
    triangles=[]
    for i,p in enumerate(prim):
        check(p['attributes']==dict(POSITION=0,NORMAL=1,TEXCOORD_0=2) and p['targets']==targets and p['indices']==9+i and p['material']==i and p.get('mode',4)==4,'Unexpected primitive layout.')
        m=d['materials'][i]
        check(m['pbrMetallicRoughness']['baseColorTexture']=={'index':i} and d['textures'][i]=={'source':i} and m.get('doubleSided') and m.get('alphaMode','OPAQUE')=='OPAQUE','Texture binding mismatch.')
        n=a[i+9]['count']
        check(0<n<=600000 and n%3==0,'Invalid triangle count.')
        raw=stream(i+9,5123,'SCALAR',2,n)
        triangles.extend((i,*tri) for tri in struct.iter_unpack('<HHH',raw))
    return vertices,morphs,images,keys,triangles

def read_batches(table,vertices,triangles):
    tag,n,nv,nt=struct.unpack_from('<4sIII',table)
    check(tag==b'B042' and nv==len(vertices) and nt==len(triangles) and 0<n<=nt,'Invalid V42 batch header.')
    cursor=16
    batches=[]
    total=0
    used=set()
    for _ in range(n):
        mat,v,t,reserved=struct.unpack_from('<BBBB',table,cursor)
        check(0<=mat<6 and 3<=v<=64 and 1<=t<=96 and reserved==0,'V42 batch bounds error.')
        cursor+=4
        ids=struct.unpack_from('<%dH'%v,table,cursor)
        cursor+=2*v
        local=table[cursor:cursor+3*t]
        cursor+=3*t
        check(len(set(ids))==v and max(ids)<nv and len(local)==3*t and set(local)==set(range(v)),'Invalid local-to-global remap.')
        check(table[cursor:aligned(cursor)]==bytes(aligned(cursor)-cursor),'Invalid batch padding.')
        cursor=aligned(cursor)
        for i,j,k in struct.iter_unpack('<BBB',local):
            check(len({i,j,k})==3 and total<nt and triangles[total]==(mat,ids[i],ids[j],ids[k]),'Triangle order or material differs from GLB.')
            total+=1
        used.update(ids)
        batches.append((mat,ids,local))
    check(cursor==len(table) and total==nt and len(used)==nv,'Batch coverage or trailing bytes error.')
    return batches


def geometry(ids,local,vertices,morphs):
    masks=[]
    values=bytearray()
    for channel in morphs:
        mask=0
        for bit,i in enumerate(ids):
            if i in channel:
                mask|=1<<bit
                values.extend(channel[i])
        masks.append(mask)
    return (MASKS.pack(*masks)+b''.join(vertices[i] for i in ids)+local+
            bytes(aligned(len(local))-len(local))+values)

def write_stream(path,source,batches):
    vertices,morphs,images,keys,triangles=source
    count=len(images)+1+len(batches)
    directory=bytearray()
    with path.open('wb') as out:
        out.seek(ROW.size*(count+1))
        def emit(kind,num,payload,a,b,c):
            directory.extend(ROW.pack(kind,num,out.tell(),len(payload),zlib.crc32(payload),a,b,c))
            out.write(payload)
            out.write(bytes(aligned(len(payload))-len(payload)))
        emit(b'KEY0',0,keys,7,3,16)
        for i,(w,h,pixels) in enumerate(images):
            emit(b'TEX0',i,pixels,w,h,4)
        for i,(mat,ids,local) in enumerate(batches):
            emit(b'GEO0',i,geometry(ids,local,vertices,morphs),mat,len(ids),len(local)//3)
        check(out.tell()<64000000,'Local stream size exceeded budget.')
        out.seek(0)
        out.write(ROW.pack(b'V043',1,count,len(images),len(batches),len(vertices),len(triangles),zlib.crc32(directory)))
        out.write(directory)

def decode_packet(packet,n,t):
    # This decoder needs only the requested packet, without global vertex IDs.
    masks=MASKS.unpack_from(packet)
    off=MASKS.size
    verts=packet[off:off+n*VERTEX.size]
    off+=len(verts)
    indices=packet[off:off+3*t]
    off+=aligned(3*t)
    check(len(verts)==16*n and set(indices)==set(range(n)) and len(indices)==3*t,'Invalid streamed vertex or index data.')
    channels=[]
    for mask in masks:
        check(mask>>n==0,'Morph mask out of range.')
        rows={}
        while mask:
            i=(mask & -mask).bit_length()-1
            rows[i]=packet[off:off+12]
            off+=12
            mask&=mask-1
        channels.append(rows)
    check(off==len(packet),'Morph payload length mismatch.')
    return verts,indices,channels

def verify_stream(path,source,batches):
    vertices,morphs,images,keys,triangles=source
    counts=[0]*len(images)
    largest=slots=deltas=tri_count=0
    size=path.stat().st_size
    with path.open('rb') as f:
        magic,version,entries,tex,groups,nv,nt,crc=ROW.unpack(f.read(ROW.size))
        check((magic,version,entries,tex,groups,nv,nt)==(b'V043',1,1+len(images)+len(batches),len(images),len(batches),len(vertices),len(triangles)),'Stream header mismatch.')
        directory=f.read(entries*ROW.size)
        check(len(directory)==entries*ROW.size and zlib.crc32(directory)==crc,'Directory checksum mismatch.')
        cursor=f.tell()
        peak=0
        for kind,num,offset,length,checksum,a,b,c in ROW.iter_unpack(directory):
            check(offset==cursor and 0<length<=262144 and offset+length<=size,'Invalid record size or alignment.')
            cursor+=aligned(length)
        check(cursor==size,'Truncated or oversized stream.')
        # Alternate ends of the directory, breaking any dependence on previous reads.
        for step in range(entries):
            i=step//2 if step%2==0 else entries-1-step//2
            kind,num,offset,length,checksum,a,b,c=ROW.unpack_from(directory,i*ROW.size)
            f.seek(offset)
            data=f.read(length)
            check(len(data)==length and zlib.crc32(data)==checksum,'Stream record checksum mismatch.')
            if i==0:
                check((kind,num,a,b,c)==(b'KEY0',0,7,3,16) and data==keys,'Keyframe data mismatch.')
            elif i<=tex:
                w,h,rgba=images[i-1]
                check((kind,num,a,b,c)==(b'TEX0',i-1,w,h,4) and data==rgba,'Texture pixel mismatch.')
                peak=max(peak,length)
            else:
                index=i-1-tex
                mat,ids,original=batches[index]
                check((kind,num,a,b,c)==(b'GEO0',index,mat,len(ids),len(original)//3),'Batch directory mismatch.')
                verts,indices,channels=decode_packet(data,b,c)
                check(indices==original,'Local triangle list changed.')
                for local,global_id in enumerate(ids):
                    check(verts[16*local:16*local+16]==vertices[global_id],'Vertex readback mismatch.')
                    for j,channel in enumerate(channels):
                        check(channel.get(local)==morphs[j].get(global_id),'Animation delta mismatch.')
                deltas+=sum(map(len,channels))
                slots+=b
                counts[mat]+=1
                tri_count+=c
                largest=max(largest,length)
    check(tri_count==nt and sum(counts)==groups and all(counts),'Stream coverage mismatch.')
    return dict(records_checked=entries,unique_vertices=nv,local_vertex_slots=slots,triangles=tri_count,
                batches=groups,batches_by_texture=counts,animation_keys=7,morph_entries=deltas,
                textures=tex,stream_bytes=size,directory_and_header_bytes=ROW.size+len(directory),
                largest_texture_bytes=peak,largest_batch_bytes=largest,
                single_texture_double_batch_estimate=ROW.size+len(directory)+len(keys)+peak+2*aligned(largest))

def digest_file(path):
    checksum=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda:f.read(65536),b''):
            checksum.update(chunk)
    return checksum.hexdigest()

def output_folder(folder):
    for base in dict.fromkeys([folder,folder.parent if folder.name.lower()=='v42_output' else folder,Path.home()/'Documents',Path.home(),Path(tempfile.gettempdir())]):
        try:
            root=base/'V43_Output'
            (root/'Share_Reports').mkdir(parents=True,exist_ok=True)
            with tempfile.TemporaryFile(dir=root/'Share_Reports'):pass
            with tempfile.TemporaryFile(dir=root):pass
            return root
        except OSError:
            pass
    raise OSError('No writable location for reports.')

def save_report(directory,report):
    name='V43_Diagnostics_'+datetime.now().strftime('%Y%m%d_%H%M%S_%f')+'.zip'
    path=directory/name
    lines=['V43 resource loading test',report['result']]
    if report['result']=='PASS':
        lines.extend(['All batches, texture pixels, animation keys and sparse deltas passed readback.',
            'The estimate includes a directory, keys, one largest texture and two largest aligned packets.',
            'Excluded: Python runtime, build buffers, rendering, decoded workspaces, I/O buffers and system overhead.',
            'Desktop test only. Console operation and actual memory consumption remain unverified.'])
    else:
        lines.extend([report['phase'],report['reason']])
    with zipfile.ZipFile(path,'x',zipfile.ZIP_DEFLATED) as out:
        out.writestr('V43_Report.json',json.dumps(report,indent=2,allow_nan=False))
        out.writestr('V43_Status.txt','\r\n'.join(lines)+'\r\n')
    with zipfile.ZipFile(path) as z:
        check(z.testzip() is None and json.loads(z.read('V43_Report.json'))==report,'Report verification failed.')
    return path

def main():
    folder=Path(os.environ['V43_SELF']).resolve().parent
    work=output_folder(folder)
    share=work/'Share_Reports'
    report={'version':43,'result':'ERROR'}
    def stage(p,label):
        report['phase']=label
        progress(p,label)
    try:
        stage(0,'Find V42 local package')
        source_path=locate(folder)
        print('Local input',ascii(str(source_path)))
        stage(10,'Check package and fingerprints')
        model,table=load_package(source_path,report)
        stage(25,'Decode geometry, textures and animation')
        source=source_model(model)
        stage(45,'Verify triangle and material order')
        batches=read_batches(table,source[0],source[4])
        stage(60,'Build aligned resource stream')
        with tempfile.TemporaryDirectory(dir=work) as td:
            pending=Path(td)/'preview.bin'
            write_stream(pending,source,batches)
            stage(75,'Test independent record loads')
            report.update(verify_stream(pending,source,batches))
            report['stream_sha256']=digest_file(pending)
            dest=work/('V43_Local_'+report['stream_sha256'][:16]+'.bin')
            stage(95,'Verify local file')
            if dest.exists():
                check(dest.stat().st_size==pending.stat().st_size and digest_file(dest)==report['stream_sha256'],'Existing stream failed verification. Move it out of V43_Output and retry.')
                report['reused']=True
            else:
                pending.rename(dest)
                report['reused']=False
        report.update(result='PASS',phase='Complete')
        print('Keep on PC:',ascii(str(dest)))
        print('Verified',report['batches'],'batches and',report['triangles'],'triangles.')
    except Exception as exc:
        # Only fixed messages may enter the shareable report. Never include a path or traceback.
        report['exception']=type(exc).__name__
        report['reason']=str(exc) if isinstance(exc,Issue) else 'Check file integrity, input version and available disk space.'
        if isinstance(exc,OSError):report['errno']=exc.errno
        print('[ERROR]',report['phase'],ascii(str(exc)))
    result=save_report(share,report)
    progress(100,'Checks passed and report verified' if report['result']=='PASS' else 'Error report saved')
    print('Share ONLY this report:',ascii(str(result)),result.stat().st_size,'bytes')
    if os.name=='nt':
        try:
            import subprocess
            explorer=Path(os.environ['SystemRoot'])/'explorer.exe'
            subprocess.Popen([str(explorer),'/select,',str(result)])
        except (OSError,KeyError):
            try:os.startfile(str(share))
            except OSError:pass
    return 0 if report['result']=='PASS' else 1

if __name__=='__main__':
    sys.exit(main())
