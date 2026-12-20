@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "F45_SCRIPT=%~f0"
set "F45_INPUT=%~1"
title FFXIII - V45 PS2 test builder
echo V45 - Offline PS2 test builder. The short result will replace the clipboard.
echo Your models stay on this computer. Nothing is posted.
py -3 -I -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto python
set "F45_RUN=py -3"
goto run
:python
python -I -c "import sys;sys.exit(sys.version_info[:2] < (3,8))" >nul 2>nul
if errorlevel 1 goto missing
set "F45_RUN=python"
:run
%F45_RUN% -I -c "import os;p=os.environ['F45_SCRIPT'];s=open(p,encoding='utf-8-sig').read().split('\n# PY45\n',1)[1];exec(compile(s,p,'exec'))"
set "F45_RC=%errorlevel%"
if not "%F45_RC%"=="0" goto failed
exit /b 0
:failed
echo If you need help, paste the V45 error text in chat. No attachment needed.
pause
exit /b %F45_RC%
:missing
echo FFXIII V45 ERROR - Python 3.8 or newer is required.
if not defined F45_NO_CLIPBOARD echo FFXIII V45 ERROR - Python 3.8 or newer is required.| "%SystemRoot%\System32\clip.exe"
pause
exit /b 1
# PY45
"""Offline V45. Builds local PS2 render tests. No downloads or game archive changes."""
import contextlib
import fnmatch
import io
import shutil
import subprocess
import time
import traceback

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


# V45 discovery. The BAT needs no other scripts, account or game installation.
patterns={43:'V43_Local_*.bin',42:'V42_Local_*.zip',41:'V41_Quantized*.glb',
          40:'V40_Sparse*.glb',39:'V39_Compact*.glb',38:'V38_PosePreview*.glb',
          37:'V37_Models*.zip',31:'V31_Diagnostics*.zip'}

def output_directory():
    roots=[]
    if os.environ.get('LOCALAPPDATA'):roots.append(Path(os.environ['LOCALAPPDATA']))
    roots.extend([Path.home()/'.local'/'share',Path(tempfile.gettempdir())])
    for root in roots:
        try:
            dest=root/'FFXIII_Converter'/'V45'
            dest.mkdir(exist_ok=True,parents=True)
            with tempfile.TemporaryFile(dir=dest):pass
            return dest
        except OSError:
            continue
    raise Issue('Cannot write the local results folder.')

def classify(path):
    for version,pattern in patterns.items():
        if fnmatch.fnmatchcase(path.name.lower(),pattern.lower()):
            return version
    return 0

def cached45(folder,prefix=''):
    # Look only one level into known V44/V45 rebuild folders. A full digest
    # must match the name. An ambiguous drag and drop needs an explicit file.
    try:
        children=[folder] if folder.name.startswith('Rebuilt_V') else list(folder.glob('Rebuilt_V*_*'))
        for d in children:
            if not re.fullmatch(r'Rebuilt_V(?:31|3[789]|4[012])_[0-9a-f]{20}',d.name):
                continue
            for path in d.glob(prefix+'*.bin'):
                if (re.fullmatch(r'[0-9a-f]{64}',path.stem) and path.is_file()
                    and 0<path.stat().st_size<=64000000 and digest_file(path)==path.stem):
                    yield path
    except OSError:
        return

def previous45(work):
    # V44 wrote a short stream ID into LastCheck.json. Only resume a PASS.
    v44=work.parent/'V44'
    try:
        info=v44/'LastCheck.json'
        if info.stat().st_size>65536:return None
        r=json.loads(info.read_bytes())
        if not isinstance(r,dict) or r.get('version')!=44 or r.get('result')!='PASS':return None
        prefix=r.get('stream')
        if not isinstance(prefix,str) or not re.fullmatch(r'[a-f0-9]{16}',prefix):return None
        matches={p.stem:p for p in cached45(v44,prefix)}
        if len(matches)==1:
            return matches.popitem()[1]
    except (OSError,ValueError,RecursionError):
        pass
    return None

def locate45(folder,arg,work):
    if arg:
        path=Path(arg).expanduser().resolve()
        if path.is_file():
            if re.fullmatch(r'[0-9a-f]{64}\.bin',path.name):return 44,path
            version=classify(path)
            check(version,'Drop the original local model or package. A diagnostics ZIP has no geometry.')
            return version,path
        check(path.is_dir(),'Input path missing. Put V45 beside V43_Output and reopen it.')
        if path.name.startswith('Rebuilt_V') or path.name in ('V44','V45'):
            matches={p.stem:p for p in cached45(path)}
            check(len(matches)==1,'No unique valid cached stream. Drop a single BIN or V41 Quantized GLB.')
            return 44,matches.popitem()[1]
        roots=[path]
    else:
        previous=previous45(work)
        if previous:return 44,previous
        roots=[folder]
        if folder.name.lower()=='share_reports':
            roots.append(folder.parent)
        if folder.name.lower() in ('v43_output','v42_output','tools'):
            roots.append(folder.parent)
        for k in ('USERPROFILE','OneDrive','OneDriveConsumer','OneDriveCommercial'):
            if os.environ.get(k):
                h=Path(os.environ[k])
                roots.extend([h/'Downloads',h/'Desktop',h/'Documents',h])
        h=Path.home()
        roots.extend([h/'Downloads',h/'Desktop',h/'Documents',h,Path(tempfile.gettempdir())])
    found=[]
    visited=set()
    for rank,root in enumerate(dict.fromkeys(roots)):
        dirs=[root,root/'V43_Output',root/'V42_Output',root/'V42_Output'/'V43_Output']
        try:
            dirs.extend(root.glob('FFXIII_V31_*'))
        except OSError:
            pass
        for directory in dirs:
            if directory in visited:continue
            visited.add(directory)
            try:
                for p in directory.iterdir():
                    v=classify(p)
                    if v and p.is_file():
                        found.append((v,-rank,p.stat().st_mtime_ns,str(p)))
            except OSError:
                continue
        if found and max(found)[0]==43:break
    check(found,'No input found. Put V45 beside V43_Output or drop V43_Local_*.bin onto it.')
    v,_,_,name=max(found)
    return v,Path(name)

def receipt43(path,sha):
    m=re.fullmatch(r'V43_Local_([0-9a-f]{16})(?: *\(\d+\))?\.bin',path.name,re.I)
    if m:check(sha.startswith(m[1].lower()),'V43 fingerprint mismatch. Keep the original and drop V42_Local_*.zip to rebuild.')
    folder=path.parent/'Share_Reports'
    if folder.is_dir():
        for zpath in sorted(folder.glob('V43_Diagnostics_*.zip'),reverse=True)[:50]:
            try:
                if zpath.stat().st_size>131072:continue
                with zipfile.ZipFile(zpath) as z:
                    if z.getinfo('V43_Report.json').file_size>65536:continue
                    r=json.loads(z.read('V43_Report.json'))
                if isinstance(r,dict) and r.get('result')=='PASS' and r.get('stream_sha256')==sha:
                    return 'matching V43 report'
            except (OSError,ValueError,RuntimeError,zipfile.BadZipFile,KeyError,zlib.error):
                continue
    return 'filename only' if m else 'internal checks only'

def log_stage(report,n,step,title):
    report['phase']=step
    progress(n,title)

def build_stream45(src,version,work,report):
    log_stage(report,6,'INPUT','Checking the selected local input')
    check(0<src.stat().st_size<=(500000000 if version==31 else 64000000),'Source is empty or outside the supported size range.')
    input_id=digest_file(src)
    if version==44:
        check(input_id==src.stem,'Rebuilt BIN checksum mismatch. Drop the V41 Quantized GLB to rebuild.')
        report['source_check']='verified cached stream'
        return src,input_id
    if version==43:
        report['source_check']=receipt43(src,input_id)
        return src,input_id
    # A verified rebuild can be reused only for identical input bytes.
    cache=work/('Rebuilt_V%d_'%version+input_id[:20])
    cache.mkdir(exist_ok=True)
    for existing in cache.glob('*.bin'):
        if re.fullmatch('[a-f0-9]{64}',existing.stem) and existing.stat().st_size<=64000000 and digest_file(existing)==existing.stem:
            report['source_check']='verified local rebuild cache'
            return existing,existing.stem
    with tempfile.TemporaryDirectory(dir=work) as td:
        tmp=Path(td)
        path=src
        if version==42:
            log_stage(report,10,'PACKAGE','Checking V42 package')
            model,table=load_package(path,{})
        else:
            actions=[(n,func) for n,func in [(37,stage37),(38,stage38),(39,stage39),(40,stage40),(41,stage41)] if n>version]
            for i,(n,func) in enumerate(actions):
                log_stage(report,8+int(21*i/len(actions)),'BUILD%d'%n,'Rebuilding V%d locally'%n)
                with open(os.devnull,'w') as silent,contextlib.redirect_stdout(silent):
                    func(path,tmp)
                path,=tmp.glob(patterns[n])
            log_stage(report,30,'BATCH','Creating the batch table')
            table=batches(path,{})
            model=path.read_bytes()
        log_stage(report,34,'REBUILD','Verifying geometry, textures and local batches')
        source=source_model(model)
        group=read_batches(table,source[0],source[4])
        pending=tmp/'rebuilt.bin'
        write_stream(pending,source,group)
        verify_stream(pending,source,group)
        check(digest_file(src)==input_id,'Input changed during processing. Close other converters and retry.')
        sha=digest_file(pending)
        dest=cache/(sha+'.bin')
        os.replace(pending,dest)
        report['source_check']='local rebuild and roundtrip'
        return dest,sha


def directory44(fd):
    size=os.fstat(fd.fileno()).st_size
    magic,rev,total,nt,ng,nv,ntri,crc=ROW.unpack(fd.read(32))
    check(magic==b'V043' and rev==1 and total==1+nt+ng and nt==6 and 1<=ng<=10000 and 3<=nv<=65535 and 1<=ntri<=ng*96,'Invalid V43 header.')
    directory=fd.read(32*total)
    check(len(directory)==32*total and zlib.crc32(directory)==crc,'Corrupt V43 directory.')
    entries=list(ROW.iter_unpack(directory))
    cursor=fd.tell()
    triangles=slots=0
    textures=set()
    for i,(tag,num,off,length,_,a,b,c) in enumerate(entries):
        check(cursor==off and 0<length<=262144 and off+length<=size,'Invalid record length or alignment.')
        cursor+=aligned(length)
        if i==0:
            check((tag,num,length,a,b,c)==(b'KEY0',0,112,7,3,16),'Missing V43 animation keys.')
        elif i<=nt:
            check((tag,num)==(b'TEX0',i-1) and 0<a<=256 and 0<b<=256 and c==4 and length==a*b*c,'Texture layout changed.')
        else:
            check((tag,num)==(b'GEO0',i-nt-1) and a<nt and 3<=b<=64 and 1<=c<=96 and length<=8192,'Invalid geometry layout.')
            slots+=b
            triangles+=c
            textures.add(a)
    check(cursor==size and triangles==ntri and slots>=nv and len(textures)==nt,'Stream coverage mismatch.')
    return entries[0],entries[1:1+nt],entries[1+nt:],ntri,nv,slots

def read44(fd,entry):
    fd.seek(entry[2])
    data=fd.read(entry[3])
    check(len(data)==entry[3] and zlib.crc32(data)==entry[4],'Record checksum failure. Rebuild from the V42 local package.')
    return data

def simulate44(path,sha,report):
    log_stage(report,40,'INDEX','Checking the resource directory and animation timeline')
    with path.open('rb') as fd:
        keyrow,images,packets,tri_count,nv,slots=directory44(fd)
        keys=list(struct.iter_unpack('<4f',read44(fd,keyrow)))
        for i,k in enumerate((0,1,0,2,0,3,0)):
            check(keys[i]==(i,int(k==1),int(k==2),int(k==3)),'Unexpected V43 pose sequence.')
        # Alternate between the keyframes and interpolated poses. Re-read all
        # packets for each pass so a stale cache cannot hide a bad seek.
        check(tri_count<=60000 and slots<=100000,'Model outside the V45 demonstration budget.')
        frames={}
        checksums=[]
        total_reads=0
        low_area=math.inf
        for frame in range(13):
            log_stage(report,41+frame*2,'FRAME%02d'%frame,'Testing animation sample %d of 13'%(frame+1))
            i=min(5,frame//2)
            blend=frame/2-i
            w=[a+(b-a)*blend for a,b in zip(keys[i][1:],keys[i+1][1:])]
            if frame in POSES:frames[frame]=[]
            texture_id=-1
            checksum=0
            moved=triangles=0
            for entry in packets:
                material,n,t=entry[5:]
                if material!=texture_id:
                    pixels=read44(fd,images[material])
                    texture_id=material
                    total_reads+=1
                raw=read44(fd,entry)
                total_reads+=1
                verts,indices,channels=decode_packet(raw,n,t)
                points=[]
                lights=[]
                for j,(x,y,z,nx,ny,nz,u,v) in enumerate(VERTEX.iter_unpack(verts)):
                    p=[x/32767,y/32767,z/32767]
                    normal=[nx/32767,ny/32767,nz/32767]
                    for k,weight in enumerate(w):
                        if not weight:continue
                        for channel,vector in ((2*k,p),(2*k+1,normal)):
                            value=channels[channel].get(j)
                            if value is not None:
                                a,b,c=FLOAT3.unpack(value)
                                vector[0]+=weight*a
                                vector[1]+=weight*b
                                vector[2]+=weight*c
                                if channel%2==0 and (a or b or c):moved+=1
                    length=math.hypot(*normal)
                    check(1e-8<length<4 and all(abs(x)<4 for x in p),'Nonfinite, invalid normal or out-of-range position.')
                    points.append(p)
                    if frame in POSES:
                        light=(0.30*normal[0]+0.48*normal[1]+0.82*normal[2])/length
                        lights.append(85+round(64*max(0.,light)))
                    checksum=zlib.crc32(struct.pack('<6fHH',*p,normal[0]/length,normal[1]/length,normal[2]/length,u,v),checksum)
                if frame in POSES:
                    frames[frame].append((material,[p+[lit] for p,lit in zip(points,lights)],verts,indices))
                for a,b,c in struct.iter_unpack('<BBB',indices):
                    px,py,pz=points[a]
                    x,y,z=points[b]
                    r,s,h=points[c]
                    x-=px
                    y-=py
                    z-=pz
                    r-=px
                    s-=py
                    h-=pz
                    area2=math.hypot(y*h-z*s,z*r-x*h,x*s-y*r)
                    check(area2>1e-14,'Degenerate triangle in a playback sample.')
                    low_area=min(low_area,area2)
                triangles+=t
            check(triangles==tri_count and bool(moved)==bool(any(w)),'Sample coverage or movement mismatch.')
            checksums.append(checksum)
        check(all(checksums[i]==checksums[0] for i in (4,8,12)) and all(checksums[i]==checksums[i+2] for i in (1,5,9)) and len(set(checksums))==7,'Animation did not return to the expected poses.')
        surfaces=[(r[5],r[6],read44(fd,r)) for r in images]
    check(digest_file(path)==sha,'Stream changed while being checked.')
    report.update(stream=sha[:16],samples=len(checksums),batches=len(packets),triangles=tri_count,
                  vertices=nv,local_vertex_slots=slots,textures=len(images),read_operations=total_reads+1+len(images),
                  batch_reads=len(checksums)*len(packets),triangle_checks=len(checksums)*tri_count,
                  min_sampled_area=low_area/2,pose_checksums=['%08x'%c for c in checksums])
    return frames,surfaces

# V45. A small, self-contained EE program. No SDK, external compiler, plug-in
# or prebuilt binary is downloaded or run. All input is treated as data.
# PS2 register and ABI references (ps2dev/ps2sdk on GitHub):
# ee/startup/src/crt0.c, ee/kernel/include/syscallnr.h, ee/graph/src/graph_mode.c,
# ee/dma/include/dma_tags.h and common/include/{gs_gp,gs_privileged,gif_tags}.h
BASE=0x100000
FILE_OFFSET=4096
TABLE=BASE+0x420
WIDTH,HEIGHT=512,448
BUFFER=WIDTH*HEIGHT*4
QW=struct.Struct('<QQ')
POSES=(0,1,2,5,6,9,10)
CYCLE=(0,1,2,1,0,5,6,5,0,9,10,9)
MODES={'PAL':(3,680,104,25),'NTSC':(2,652,50,30)}
MAX_LOAD=24*1024*1024
ELF_HEADER=struct.Struct('<16sHH5I6H')
PHDR=struct.Struct('<8I')

# Fixed source, no text from local files can enter the assembler. Branches
# have explicit delay slots. The only output devices touched are GS and GIF.
EE_SOURCE="""
    li gp BASE
    li a0 BASE
    li a1 -1
    li a2 131072
    li a3 ARGS
    li t0 EXIT
    li v1 60           # SetupThread
    syscall
    addu sp v0 zero
    li a0 END
    li a1 -1
    li v1 61           # SetupHeap
    syscall
    li a0 0
    li v1 100          # FlushCache before the first DMA read
    syscall
    li t0 0x12000000
    li t1 0x200
    sd t1 0x1000 t0    # GS reset
    sync
    sd zero 0x1000 t0
    sd zero 0x1040 t0  # Host to GS
    li a0 0x7700
    li v1 113          # GsPutIMR
    syscall
    syncp
    nop
    li a0 1
    li a1 MODE
    li a2 0
    li v1 2            # SetGsCrt, interlaced field
    syscall
    li s0 0x12000000
    li s1 0x1000a000
    li s2 TABLE
    li s3 0x1000e000
    li t0 0x10003000
    li t1 1
    sw t1 0 t0         # Reset GIF
    sync
    sw zero 16 t0      # GIF_MODE
    lw t2 0 s3
    nop
    ori t2 t2 1
    sw t2 0 s3         # Enable DMA
    sd zero 0 s0
    sd zero 0xe0 s0
    ld t0 -32 s2
    nop
    sd t0 0xa0 s0      # DISPLAY2
    sync
submit:
    lw s4 0 s2         # DMA chain head
    lw s5 4 s2         # completed frame to display
    lw s6 8 s2         # fields to wait, zero for upload
    lw s2 12 s2        # next entry
    li t0 2
    sd t0 0x1000 s0    # acknowledge previous FINISH
    li t0 4
    sw t0 16 s3        # Clear GIF DMA status
    sw zero 32 s1
    sw zero 16 s1
    sw s4 48 s1        # D2_TADR
    sync
    li t0 0x105
    sw t0 0 s1         # Chain, memory to GIF, tag transfer off
    sync
    li t2 LIMIT
dma_wait:
    lw t0 0 s1
    nop
    andi t0 t0 0x100
    beq t0 zero finish
    nop
    addiu t2 t2 -1
    bne t2 zero dma_wait
    nop
    beq zero zero failed
    nop
finish:
    li t2 LIMIT
finish_wait:
    ld t0 0x1000 s0
    nop
    andi t0 t0 2
    bne t0 zero ready
    nop
    addiu t2 t2 -1
    bne t2 zero finish_wait
    nop
    beq zero zero failed
    nop
ready:
    beq s6 zero submit
    nop
field:
    li t0 8
    sd t0 0x1000 s0    # acknowledge VSINT, then wait for next field
    sync
    li t2 LIMIT
vsync:
    ld t0 0x1000 s0
    nop
    andi t0 t0 8
    bne t0 zero tick
    nop
    addiu t2 t2 -1
    bne t2 zero vsync
    nop
    beq zero zero failed
    nop
tick:
    addiu s6 s6 -1
    bne s6 zero field
    nop
    sd s5 0x90 s0      # DISPFB2, switch only on vertical blank
    li t0 0x8046
    sd t0 0 s0         # PMODE, circuit 2
    sync
    beq zero zero submit
    nop
failed:
    li t0 0x2018b0
    sd t0 0xe0 s0      # Red background on a stalled device
    li t0 0x80a5
    sd t0 0 s0
    sync
stop:
    beq zero zero stop
    nop
"""

def ee_code(mode,end):
    regs={s:i for i,s in enumerate(('zero at v0 v1 a0 a1 a2 a3 t0 t1 t2 t3 t4 t5 t6 t7 '
                                     's0 s1 s2 s3 s4 s5 s6 s7 t8 t9 k0 k1 gp sp fp ra').split())}
    args={'BASE':BASE,'END':end,'EXIT':BASE+0x3e0,'ARGS':BASE+0x800,
          'MODE':MODES[mode][0],'TABLE':TABLE,'LIMIT':0x2000000}
    words=[]
    labels={}
    branches=[]
    for source in EE_SOURCE.splitlines():
        line=source.partition('#')[0].strip()
        if not line:continue
        if line.endswith(':'):
            labels[line[:-1]]=len(words)
            continue
        op,*a=line.split()
        if op=='li':
            r=regs[a[0]]
            value=args[a[1]] if a[1] in args else int(a[1],0)
            if -32768<=value<=32767:
                words.append(0x24000000|r<<16|(value&65535))
            else:
                words.extend((0x3c000000|r<<16|(value>>16),0x34000000|r<<21|r<<16|(value&65535)))
        elif op in ('beq','bne'):
            branches.append((len(words),a[2]))
            words.append((4+(op=='bne'))<<26|regs[a[0]]<<21|regs[a[1]]<<16)
        elif op in ('sw','lw','sd','ld'):
            code={'sw':43,'lw':35,'sd':63,'ld':55}[op]
            words.append(code<<26|regs[a[2]]<<21|regs[a[0]]<<16|(int(a[1],0)&65535))
        elif op in ('ori','andi','addiu'):
            code={'ori':13,'andi':12,'addiu':9}[op]
            words.append(code<<26|regs[a[1]]<<21|regs[a[0]]<<16|(int(a[2],0)&65535))
        elif op=='addu':
            words.append(regs[a[1]]<<21|regs[a[2]]<<16|regs[a[0]]<<11|33)
        else:
            words.append({'syscall':12,'sync':15,'syncp':0x40f,'nop':0}[op])
    for index,name in branches:
        delta=labels[name]-index-1
        check(-32768<=delta<=32767 and words[index+1]==0,'EE branch layout.')
        words[index]|=delta&65535
    code=struct.pack('<%dI'%len(words),*words)
    check(len(code)<=0x3e0,'EE program overflow.')
    # ExitThread trampoline for the kernel, never used in the render loop.
    return code.ljust(0x3e0,b'\0')+struct.pack('<4I',0x24030023,12,0x1000ffff,0)

def executable(mode,chains,payload):
    size=4096+len(payload)
    check(size<=MAX_LOAD,'Test load segment too large.')
    ident=b'\x7fELF\x01\x01\x01'+bytes(9)
    hdr=ELF_HEADER.pack(ident,2,8,1,BASE,52,0,0x20924001,52,32,1,0,0,0)
    hdr+=PHDR.pack(1,FILE_OFFSET,BASE,BASE,size,size,7,4096)
    page=bytearray(4096)
    code=ee_code(mode,BASE+size)
    page[:len(code)]=code
    _,dx,dy,fields=MODES[mode]
    display=dx|(dy<<12)|(4<<23)|(2559<<32)|((HEIGHT-1)<<44)
    struct.pack_into('<Q',page,0x400,display)
    # First upload, then a cyclic table. End sample 12 equals the next rest.
    for i,chain in enumerate(chains):
        frame=(i-1)%2
        dest=frame*(BUFFER//8192)|(WIDTH//64)<<9
        delay=0 if i==0 else fields
        nextrow=TABLE+16*(i+1 if i<12 else 1)
        struct.pack_into('<4I',page,TABLE-BASE+16*i,chain,dest,delay,nextrow)
    return hdr.ljust(FILE_OFFSET,b'\0')+page+payload

def ad(*pairs):
    # GIF packed A+D, one register write per quadword.
    return QW.pack((1<<60)|0x8000|len(pairs),14)+b''.join(QW.pack(v,r) for r,v in pairs)

def frame_setup(side,step):
    # PSMCT32 and PSMZ32, 512 x 448. Clear depth with ZTST=ALWAYS.
    writes=[(0x1a,1),(0x4c,(side*BUFFER//8192)|((WIDTH//64)<<16)),
            (0x4e,2*BUFFER//8192),(0x18,0),(0x40,((WIDTH-1)<<16)|((HEIGHT-1)<<48)),
            (0x46,1),(0x45,0),(0x22,0),(0x47,0x30000),(0,6)]
    def rect(x,y,w,h,rgb):
        writes.extend(((1,0x3f80000080000000|rgb),(5,(x<<4)|(y<<20)),
                       (5,((x+w)<<4)|((y+h)<<20))))
    rect(0,0,WIDTH,HEIGHT,0x21150e)
    # A moving cyan segment remains visible even if model rendering fails.
    for j in range(12):
        rect(162+j*16,409,12,5,0xd5e44c if j==step else 0x554435)
    writes.extend(((0x47,0x50000),(8,5),(0x14,0x61),(1,0x3f80000080808080)))
    return ad(*writes)

def project45(frames,surfaces,report):
    log_stage(report,68,'PROJECTION','Fitting seven poses to one fixed camera')
    # Slight angle to separate moving limbs in depth. All projected vertices
    # are in front of the camera, with one common depth scale for every pose.
    bounds=[math.inf,-math.inf,math.inf,-math.inf,math.inf,-math.inf]
    for batches45 in frames.values():
        for _,points,_,_ in batches45:
            for j,(x,y,z,light) in enumerate(points):
                xx=(0.96*x-0.28*z)*0.81
                zz=0.96*z+0.28*x
                yy=-y+zz*0.06
                points[j]=(xx,yy,zz,light)
                for k,axis in enumerate((xx,yy,zz)):
                    bounds[2*k]=min(bounds[2*k],axis)
                    bounds[2*k+1]=max(bounds[2*k+1],axis)
    x0,x1,y0,y1,z0,z1=bounds
    check(x1>x0 and y1>y0 and z1>z0,'Empty camera volume.')
    scale=min(432/(x1-x0),360/(y1-y0))
    cx=(x1+x0)/2
    cy=(y1+y0)/2
    for packets in frames.values():
        for material,points,verts,indices in packets:
            w,h,_=surfaces[material]
            for j,(x,y,z,light) in enumerate(points):
                sx=round(16*(256+(x-cx)*scale))
                sy=round(16*(214+(y-cy)*scale))
                sz=1+round((z-z0)*0xfffffe/(z1-z0))
                u,v=struct.unpack_from('<HH',verts,j*16+12)
                # Undo the OBJ-to-GLB V flip made by V38. The original model
                # UVs already used the top row of these maps as the origin.
                v=65535-v
                uv=((u*w*16+32767)//65535)|(((v*h*16+32767)//65535)<<16)
                check(0<sx<WIDTH*16 and 0<sy<HEIGHT*16 and 0<sz<=0xffffff,'Outside viewport.')
                rgbaq=0x3f80000080000000|(light*0x010101)
                points[j]=struct.pack('<QQQ',rgbaq,uv,sx|(sy<<16)|(sz<<32))

def draw_lists(frames,surfaces,report):
    project45(frames,surfaces,report)
    log_stage(report,74,'PACK','Building texture transfers and GS triangle lists')
    payload=bytearray()
    shared={}
    def append(block):
        address=BASE+4096+len(payload)
        check(len(block)%16==0 and address+len(block)<=BASE+MAX_LOAD,'EE segment capacity exceeded.')
        payload.extend(block)
        return address
    def ref(block,reuse=False):
        if reuse and block in shared:return shared[block]
        q=len(block)//16
        check(0<q<=65535,'DMA size outside range.')
        result=QW.pack((append(block)<<32)|(3<<28)|q,0)
        if reuse:shared[block]=result
        return result
    # REFE is the final tag. IRQ, tag transfer and scratchpad are all off.
    final=ref(ad((0x61,0)))
    last=QW.pack(QW.unpack(final)[0]&~(7<<28),0)
    vram=3*BUFFER
    bindings=[]
    uploads=[]
    for w,h,pixels in surfaces:
        check(w in (64,128,256) and h in (32,64,128,256) and len(pixels)==4*w*h,
              'Unsupported PSMCT32 dimensions.')
        check(vram%8192==0 and vram+len(pixels)<=4*1024*1024,'GS memory budget exceeded.')
        base=vram//256
        stride=w//64
        setup=ad((0x50,(base<<32)|(stride<<48)),(0x51,0),(0x52,w|(h<<32)),(0x53,0))
        image=QW.pack((2<<58)|0x8000|(len(pixels)//16),0)
        uploads.append(ref(setup+image+pixels))
        tex0=base|(stride<<14)|((w.bit_length()-1)<<26)|((h.bit_length()-1)<<30)
        bindings.append(ref(ad((6,tex0),(0,0x11b)))) # Gouraud shading, texture, fixed UV
        vram+=len(pixels)
    uploads.extend((ref(ad((0x3f,0))),last))
    chains=[append(b''.join(uploads))]
    steps={}
    for pose,packets in frames.items():
        draw=[]
        material=-1
        for mat,points,_,idx in packets:
            if material!=mat:
                draw.append(bindings[mat])
                material=mat
            # REGLIST with three registers per vertex (RGBAQ, UV, XYZ2).
            tag=QW.pack((3<<60)|(1<<58)|0x8000|len(idx),0x531)
            draw.append(ref(tag+b''.join(points[i] for i in idx)+bytes(8*(len(idx)%2)),True))
        steps[pose]=b''.join(draw)
    for i,pose in enumerate(CYCLE):
        first=ref(frame_setup(i%2,i))
        chains.append(append(first+steps[pose]+last))
    report.update(gs_bytes=vram,gs_remaining=4194304-vram,load_bytes=len(payload)+4096,
                  stored_geometry_packets=len(shared),unique_poses=len(steps),cycle_steps=len(CYCLE))
    return chains,bytes(payload)

class Preview45:
    # Desktop only. Read one frame back from the checked GS packets. This
    # small software reference omits GS-specific rounding and TV interlacing.
    def __init__(self):
        self.depth=[0]*(WIDTH*HEIGHT)
        self.rgb=bytearray(b'\x0e\x15\x21'*(WIDTH*HEIGHT))
        self.remaining=12000000
        self.drawn=0
        for j in range(12):
            color=b'\x4c\xe4\xd5' if j==0 else b'\x35\x44\x55'
            for y in range(409,414):
                off=3*(y*WIDTH+162+j*16)
                self.rgb[off:off+36]=color*12

    def draw(self,packet,indices,texture):
        w,h,pix=texture
        it=struct.iter_unpack('<QQQ',packet[16:16+len(indices)*24])
        def unpack(word):
            c,uv,xyz=word
            return ((xyz&65535)/16,((xyz>>16)&65535)/16,xyz>>32,
                    (uv&16383)/16-.5,((uv>>16)&16383)/16-.5,c&255)
        for t in range(0,len(indices),3):
            ax,ay,az,au,av,ac=unpack(next(it))
            bx,by,bz,bu,bv,bc=unpack(next(it))
            cx,cy,cz,cu,cv,cc=unpack(next(it))
            area=(bx-ax)*(cy-ay)-(by-ay)*(cx-ax)
            if not area:continue
            x0,x1=math.ceil(min(ax,bx,cx)),math.floor(max(ax,bx,cx))
            y0,y1=math.ceil(min(ay,by,cy)),math.floor(max(ay,by,cy))
            self.remaining-=(x1-x0+1)*(y1-y0+1)
            check(self.remaining>=0,'Excessive overdraw in reference frame.')
            for y in range(y0,y1+1):
                for x in range(x0,x1+1):
                    b=((x-ax)*(cy-ay)-(y-ay)*(cx-ax))/area
                    c=((bx-ax)*(y-ay)-(by-ay)*(x-ax))/area
                    a=1-b-c
                    if min(a,b,c)<0:continue
                    slot=y*WIDTH+x
                    z=int(az*a+bz*b+cz*c)
                    if z<self.depth[slot]:continue
                    if self.depth[slot]==0:self.drawn+=1
                    self.depth[slot]=z
                    u=min(w-1,max(0,au*a+bu*b+cu*c))
                    v=min(h-1,max(0,av*a+bv*b+cv*c))
                    light=(ac*a+bc*b+cc*c)/128
                    s,l=int(u),int(v)
                    du,dv=u-s,v-l
                    p=4*(l*w+s)
                    right=4 if s<w-1 else 0
                    down=4*w if l<h-1 else 0
                    for k in range(3):
                        top=pix[p]*(1-du)+pix[p+right]*du
                        bottom=pix[p+down]*(1-du)+pix[p+down+right]*du
                        self.rgb[slot*3+k]=min(255,round(((1-dv)*top+dv*bottom)*light))
                        p+=1

    def save(self,path):
        check(self.drawn>0,'Reference frame empty.')
        def chunk(tag,raw):
            return struct.pack('>I',len(raw))+tag+raw+struct.pack('>I',zlib.crc32(tag+raw))
        rows=b''.join(b'\0'+self.rgb[i:i+WIDTH*3] for i in range(0,len(self.rgb),WIDTH*3))
        data=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',WIDTH,HEIGHT,8,2,0,0,0))
        data+=chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b'')
        path.write_bytes(data)
        check(path.read_bytes()==data,'Preview readback failed.')

def audit45(elf,mode,frames,surfaces,preview=None):
    # Re-open the on-disk executable and walk the physical addresses that the
    # EE and GIF DMA channel will see. This checks structure, not hardware.
    fields=ELF_HEADER.unpack_from(elf)
    check(fields[0]==b'\x7fELF\x01\x01\x01'+bytes(9) and fields[1:6]==(2,8,1,BASE,52)
          and fields[7:11]==(0x20924001,52,32,1),'Unexpected ELF header.')
    kind,offset,virtual,physical,size,mem,flags,align=PHDR.unpack_from(elf,52)
    check((kind,offset,virtual,physical,flags,align)==(1,4096,BASE,BASE,7,4096)
          and 4096<size==mem==len(elf)-offset and size<=MAX_LOAD,'Bad ELF load range.')
    segment=memoryview(elf)[offset:]
    code=ee_code(mode,BASE+size)
    check(segment[:len(code)]==code,'EE code readback failed.')
    display,=struct.unpack_from('<Q',segment,0x400)
    check((display&4095,(display>>12)&2047,(display>>23)&15,(display>>32)&4095,display>>44)
          ==(*MODES[mode][1:3],4,2559,447),'Display setup mismatch.')
    def read_at(addr,count):
        start=addr-BASE
        check(not addr%16 and 4096<=start<start+count<=size,'DMA address outside loaded data.')
        return segment[start:start+count]
    def walk(addr):
        for _ in range(21000):
            tag,pad=QW.unpack(read_at(addr,16))
            count,control,target=tag&65535,(tag>>16)&65535,tag>>32
            check(not pad and count>0 and control in (0x3000,0),'Invalid REF or REFE.')
            yield read_at(target,count*16)
            if control==0:return
            addr+=16
        raise Issue('Unterminated DMA chain.')
    row=TABLE
    material_regs=[]
    for i in range(13):
        check(row==TABLE+16*i,'Broken frame table.')
        head,disp,wait,row=struct.unpack_from('<4I',segment,row-BASE)
        chain=list(walk(head))
        check(chain[-1]==ad((0x61,0)),'Missing GS FINISH.')
        if i==0:
            check(len(chain)==8 and wait==0 and chain[-2]==ad((0x3f,0)),'Bad texture upload chain.')
            vram=3*BUFFER
            for block,(w,h,pix) in zip(chain,surfaces):
                check(len(block)==96+len(pix) and block[96:]==pix,'Texture data mismatch.')
                cmd=list(QW.iter_unpack(block[:96]))
                check(cmd[0]==(0x1000000000008004,14) and cmd[1]==((vram//256)<<32|(w//64)<<48,80)
                      and cmd[2:5]==[(0,81),(w|(h<<32),82),(0,83)]
                      and cmd[5]==(0x0800000000008000+len(pix)//16,0),'Bad texture transfer.')
                material_regs.append((vram//256,w//64,w.bit_length()-1,h.bit_length()-1))
                vram+=len(pix)
            check(vram<=4194304,'Texture overlap.')
            continue
        side=(i-1)%2
        check(disp==4096+112*side and wait==MODES[mode][3] and chain[0]==frame_setup(side,i-1),
              'Buffer selection or display timing mismatch.')
        slot=1
        material=-1
        for mat,points,_,indices in frames[CYCLE[i-1]]:
            if mat!=material:
                cmd=list(QW.iter_unpack(chain[slot]))
                check(len(cmd)==3 and cmd[0]==(0x1000000000008002,14) and cmd[1][1]==6
                      and cmd[2]==(0x11b,0),'Primitive setup mismatch.')
                tex=cmd[1][0]
                check((tex&16383,(tex>>14)&63,(tex>>26)&15,(tex>>30)&15)==material_regs[mat]
                      and tex>>34==0 and (tex>>20)&63==0,'TEX0 mismatch.')
                material=mat
                slot+=1
            packet=chain[slot]
            tag,regs=QW.unpack_from(packet)
            check(tag==0x3400000000008000+len(indices) and regs==0x531 and
                  packet[16:]==b''.join(points[j] for j in indices)+bytes(8*(len(indices)%2)),'Vertex list or draw order mismatch.')
            if i==1 and preview is not None:preview.draw(packet,indices,surfaces[mat])
            slot+=1
        check(slot==len(chain)-1,'Extra draws at end of frame.')
    check(row==TABLE+16,'Last frame does not loop.')

def build_tests(work,frames,surfaces,r):
    chains,payload=draw_lists(frames,surfaces,r)
    r['hardware_tested']=False
    r['elf_sha256']={}
    r['elf_files_checked']=0
    with tempfile.TemporaryDirectory(dir=work) as td:
        folder=Path(td)/'Test'
        folder.mkdir()
        preview=Preview45()
        for i,mode in enumerate(MODES):
            log_stage(r,80+i*8,'ELF_'+mode,'Writing and checking the '+mode+' test executable')
            target=folder/('V45'+mode+'.ELF')
            elf=executable(mode,chains,payload)
            target.write_bytes(elf)
            saved=target.read_bytes()
            check(saved==elf,'ELF failed readback.')
            audit45(saved,mode,frames,surfaces,preview if i==0 else None)
            r['elf_sha256'][mode]=SHA(saved)
            r['elf_files_checked']+=1
        log_stage(r,95,'PREVIEW','Saving a desktop reference image of the first frame')
        preview.save(folder/'Preview.png')
        r['preview_pixels']=preview.drawn
        log_stage(r,97,'SAVE','Saving both test programs locally')
        note="""V45 local PS2 render test

Open Preview.png to see a desktop estimate of the first frame.\n\nChoose one ELF for the console and display. V45PAL.ELF uses 50 Hz.
V45NTSC.ELF uses 60 Hz. Each file is standalone. Use an existing homebrew
ELF loader or emulator. Keep the files private since they include model data.

Expected display: dark blue background, a textured model and a row of
12 ticks near the bottom. A cyan tick moves about twice per second.
The model cycles through three pose changes and returns to rest. The
camera is fixed. The PC precomputes positions and lighting. The PS2 program
sends the textures and triangle lists to the GS, then loops until reset.
The opaque preview materials can show rough hair edges or accessory seams.\nThere are no controller, file write, save or network operations.

A red screen can indicate a DMA or graphics timeout. If reporting a test,
say which mode, emulator or console you used, what you saw and whether
the tick moved. No upload is required. Desktop checks cannot prove boot,
image quality, animation speed or game compatibility on a real console.
"""
        (folder/'Readme.txt').write_bytes(note.replace('\n','\r\n').encode('ascii'))
        # Publish only a complete pair. Reuse an identical directory, and
        # leave any unrelated or changed files from earlier runs untouched.
        label='PS2_Test_'+r['stream']
        for number in range(100):
            dest=work/(label+('_%d'%number if number else ''))
            if not dest.exists():
                folder.rename(dest)
                break
            if (dest.is_dir() and not dest.is_symlink() and
                all((dest/f.name).is_file() and (dest/f.name).stat().st_size==f.stat().st_size and
                    digest_file(dest/f.name)==digest_file(f) for f in folder.iterdir())):
                break
        else:raise Issue('Too many output directories with conflicting contents.')
    r['output_folder']=dest.name
    print('Local PS2 tests:',ascii(str(dest)))


def copy_result(summary):
    # Plain ASCII text goes to the Windows Clipboard. Do not read the previous
    # clipboard, the browser, credentials or other application windows.
    if os.name!='nt' or os.environ.get('F45_NO_CLIPBOARD')=='1':
        return False
    try:
        clip=Path(os.environ['SystemRoot'])/'System32'/'clip.exe'
        for _ in range(3):
            result=subprocess.run([str(clip)],input=summary.encode('ascii'),timeout=3,
                                  stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            if result.returncode==0:return True
            time.sleep(.15)
    except (OSError,KeyError,subprocess.SubprocessError,UnicodeError):
        return False
    return False

def summarize(r):
    # Only controlled fields enter the clipboard. No filenames or system text.
    label='FFXIII V45 | '+r['result']+' | '+('V%d'%r['input_version'] if 'input_version' in r else 'auto')
    if r['result']=='PASS':
        return label+' | {samples}/13 samples | {elf_files_checked}/2 ELF checked PAL+NTSC | {preview_pixels} model pixels | {triangles} triangles | {textures} textures | stream {stream} | PS2 boot untested'.format(**r)
    return label+' | {phase} | {error_type} L{line} | {hint}'.format(**r)

def main():
    report={'version':45,'result':'ERROR','phase':'START'}
    work=None
    started=time.perf_counter()
    try:
        folder=Path(os.environ['F45_SCRIPT']).resolve().parent
        work=output_directory()
        log_stage(report,1,'LOCATE','Looking for a checked V44 cache or a local model')
        v,src=locate45(folder,os.getenv('F45_INPUT','').strip().strip('"'),work)
        report['input_version']=v
        print('Using V%d'%v,ascii(str(src)))
        path,sha=build_stream45(src,v,work,report)
        frames,surfaces=simulate44(path,sha,report)
        build_tests(work,frames,surfaces,report)
        report.update(result='PASS',phase='COMPLETE')
        progress(100,'Playback and ELF file checks passed')
    except Exception as exc:
        # Keep exceptions / arbitrary input values out of the shared summary.
        frames=traceback.extract_tb(exc.__traceback__)
        lines=[f.lineno for f in frames if f.filename==os.getenv('F45_SCRIPT') and f.name not in ('check','require')]
        phase=report['phase']
        if phase=='LOCATE':
            hint='Drop the V44 rebuild folder or V41 Quantized GLB on V45.'
        elif phase=='START':
            hint='Check local write permissions.'
        elif isinstance(exc,PermissionError):
            hint='Close applications locking the input and check permissions.'
        elif isinstance(exc,OSError) and exc.errno==28:
            hint='Free disk space for the local rebuild.'
        elif phase in ('PROJECTION','PACK','ELF_PAL','ELF_NTSC','SAVE','PREVIEW'):
            hint='Test build incomplete. Paste this line to diagnose.'
        elif report.get('input_version')==44:
            hint='Drop V41_Quantized*.glb on V45 to rebuild.'
        elif report.get('input_version')==43:
            hint='Check V43 data. Drop V42_Local_*.zip onto this BAT to rebuild.'
        else:
            hint='Check that the selected input is complete and unmodified.'
        report.update(error_type=type(exc).__name__,line=lines[-1] if lines else 0,hint=hint)
        print('Local error:',ascii(str(exc))[:300])
    report['elapsed_seconds']=round(time.perf_counter()-started,3)
    message=summarize(report)
    print('\n'+message)
    if work:
        try:
            with tempfile.TemporaryDirectory(dir=work) as td:
                for name,content in [('LastResult.txt',message),('LastCheck.json',json.dumps(report,indent=2))]:
                    temp=Path(td)/name
                    temp.write_bytes((content+'\r\n').encode('ascii'))
                    os.replace(temp,work/name)
            print('Local result:',ascii(str(work/'LastResult.txt')))
        except OSError:
            print('Warning: Could not save a local copy. The result is shown above.')
    if copy_result(message):
        print('Result copied. If needed, press Ctrl+V in chat and send. No file attachment.')
    else:
        print('Automatic copy unavailable or disabled. Use the single FFXIII V45 line above if needed.')
    if report['result']=='PASS':
        print('Open Preview.png for a desktop reference. PS2 boot and speed are untested.')
        if os.name=='nt' and sys.stdin is not None and sys.stdin.isatty():
            try:
                # The default is to close. No folder is opened unless requested.
                choice=Path(os.environ['SystemRoot'])/'System32'/'choice.exe'
                answer=subprocess.run([str(choice),'/C','OQ','/N','/T','20','/D','Q','/M',
                                       'O = open results folder, Q = close. Auto-close in 20 seconds.'])
                if answer.returncode==1:os.startfile(str(work/report['output_folder']))
                elif answer.returncode!=2:time.sleep(10)
            except (OSError,KeyError,subprocess.SubprocessError):
                time.sleep(10)
    return 0 if report['result']=='PASS' else 1

# V43 package verification and stream builder.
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

# V42 batch table and conversion stages. Used only when a rebuild is needed.
def require(ok,reason):
    if not ok: raise ValueError(reason)

def batches(path,report):
    data=path.read_bytes()
    magic,version,total,length,tag=struct.unpack_from('<4sIII4s',data)
    require((magic,version,total,tag)==(b'glTF',2,len(data),b'JSON'),'Invalid GLB header')
    doc=json.loads(data[20:20+length])
    size,tag=struct.unpack_from('<I4s',data,20+length)
    body=memoryview(data)[28+length:]
    require(tag==b'BIN\0' and size==len(body) and doc['asset']['generator']=='V41 Quantized Preview','Expected V41 Quantized GLB')
    def block(i):
        v=doc['bufferViews'][i]
        a=v.get('byteOffset',0)
        b=a+v['byteLength']
        require(v['buffer']==0 and 0<=a<b<=size,'Invalid buffer range')
        return body[a:b]
    acc=doc['accessors']
    count=acc[0]['count']
    require(0<count<=65535 and len(acc)==17 and len(doc['images'])==6,'Unexpected V41 layout')
    for i in (0,1,2):
        a=acc[i]
        require(a['count']==count and a['normalized'] and a['componentType']==(5123 if i==2 else 5122) and len(block(a['bufferView']))==count*(4 if i==2 else 8),'Attribute mismatch')
    texture_bytes=0
    for im in doc['images']:
        png=block(im['bufferView'])
        require(png[:8]==b'\x89PNG\r\n\x1a\n','Bad PNG signature')
        w,h=struct.unpack_from('>II',png,16)
        require(0<w<=256 and 0<h<=256,'Unexpected texture dimensions')
        texture_bytes+=w*h*4
        pos=8
        while pos<len(png):
            length,kind=struct.unpack_from('>I4s',png,pos)
            end=pos+8+length
            require(end+4<=len(png) and zlib.crc32(png[pos+4:end])==struct.unpack_from('>I',png,end)[0],'PNG checksum failed')
            pos=end+4
        require(kind==b'IEND','Incomplete PNG')
    for a in acc[3:9]:
        s=a['sparse']
        idx=block(s['indices']['bufferView'])
        val=block(s['values']['bufferView'])
        require(len(idx)==s['count']*2 and len(val)==s['count']*12 and a['count']==count,'Bad sparse data')
        ids=[j for j, in struct.iter_unpack('<H',idx)]
        require(ids and ids==sorted(set(ids)) and ids[-1]<count,'Invalid morph IDs')
    prim=doc['meshes'][0]['primitives']
    require(len(prim)==6 and len(doc['animations'])==1,'Unexpected surface or clip count')
    chunks=[]
    expected=[]
    for p in prim:
        mat=p['material']
        require(0<=mat<len(doc['materials']) and p.get('mode',4)==4,'Invalid primitive')
        a=acc[p['indices']]
        raw=block(a['bufferView'])
        require(a['componentType']==5123 and len(raw)==2*a['count'] and len(raw)%6==0,'Invalid index stream')
        mapping={}
        local=[]
        for tri in struct.iter_unpack('<HHH',raw):
            require(max(tri)<count and len(set(tri))==3,'Invalid triangle')
            if len(mapping)+sum(i not in mapping for i in tri)>64 or len(local)>=288:
                chunks.append((mat,list(mapping),local))
                mapping,local={},[]
            local.extend(mapping.setdefault(i,len(mapping)) for i in tri)
            expected.append((mat,*tri))
        if local:chunks.append((mat,list(mapping),local))
    # Custom little-endian batch table. Each record contains material, vertex
    # count, triangle count, reserved byte, uint16 remap and byte indices.
    table=bytearray(struct.pack('<4sIII',b'B042',len(chunks),count,len(expected)))
    for mat,ids,indices in chunks:
        table.extend(struct.pack('<BBBB',mat,len(ids),len(indices)//3,0))
        table.extend(struct.pack('<%dH'%len(ids),*ids))
        table.extend(bytes(indices))
        table.extend(bytes(-len(table)%16))
    cursor=16
    decoded=[]
    for _ in chunks:
        mat,n,t,_=struct.unpack_from('<BBBB',table,cursor)
        cursor+=4
        ids=struct.unpack_from('<%dH'%n,table,cursor)
        cursor+=2*n
        for i,j,k in struct.iter_unpack('<BBB',table[cursor:cursor+3*t]):
            decoded.append((mat,ids[i],ids[j],ids[k]))
        cursor=(cursor+3*t+15)//16*16
    require(expected and decoded==expected and cursor==len(table),'Batch roundtrip failed')
    report.update(vertices=count,triangles=len(expected),batches=len(chunks),max_local_vertices=max(len(x[1]) for x in chunks),
        max_triangles=max(len(x[2])//3 for x in chunks),batch_table_bytes=len(table),base_rgba8_bytes=texture_bytes,
        max_staged_geometry_bytes=max(len(v)*20+len(idx) for _,v,idx in chunks),model_bytes=len(data),
        model_sha256=hashlib.sha256(data).hexdigest(),batch_sha256=hashlib.sha256(table).hexdigest())
    return table

def stage37(input_file, work):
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
        outpath=work/('V37_Models_'+stamp+'.zip')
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
        output=work/('V37_Diagnostics_'+stamp+'.zip')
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

    run(input_file)

def stage38(input_file, work):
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
        model=work/('V38_PosePreview_'+stamp+'.glb')
        archive=work/('V38_Diagnostics_'+stamp+'.zip')
        with model.open('xb') as f:f.write(glb)
        check(model.read_bytes()==glb,'Output readback failed')
        with zipfile.ZipFile(archive,'x',zipfile.ZIP_DEFLATED) as out:
            out.writestr('V38_Status.txt','\n'.join(status))
            out.writestr('V38_Transitions.csv',report.getvalue())
            out.writestr('V38_Structure.json',json.dumps(parsed,indent=2))
        with zipfile.ZipFile(archive) as out:check(out.testzip() is None,'ZIP check failed')
        print('Preview',model)
        print('Report',archive)

    build(input_file)

def stage39(input_file, work):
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
        model=work/('V39_Compact_'+stamp+'.glb')
        archive=work/('V39_Diagnostics_'+stamp+'.zip')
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

    run(input_file)

def stage40(input_file, work):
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
        model=work/('V40_Sparse_'+stamp+'.glb')
        archive=work/('V40_Diagnostics_'+stamp+'.zip')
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

    run(input_file)

def stage41(input_file, work):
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
        model=work/('V41_Quantized_'+stamp+'.glb')
        preview=work/('V41_Preview_'+stamp+'.glb')
        archive=work/('V41_Diagnostics_'+stamp+'.zip')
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

    run(input_file)


if __name__=='__main__':
    sys.exit(main())
