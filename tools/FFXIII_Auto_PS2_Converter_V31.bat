@echo off
setlocal
set "FFX_BAT=%~f0"
echo V31 build 1
powershell.exe -NoProfile -Command "$s=[IO.File]::ReadAllText($env:FFX_BAT); $m='# POWERSHELL PAYLOAD'; $p=$s.Substring($s.LastIndexOf($m)+$m.Length); $t=$null; $e=$null; [void][System.Management.Automation.Language.Parser]::ParseInput($p,[ref]$t,[ref]$e); if($e.Count){$e | ForEach-Object {Write-Host ($_.Extent.StartLineNumber.ToString()+': '+$_.Message) -ForegroundColor Red}; exit 1}; Write-Host 'PowerShell syntax check passed'; & ([scriptblock]::Create($p))"
set "FFX_RC=%ERRORLEVEL%"
pause
exit /b %FFX_RC%
# POWERSHELL PAYLOAD
$ErrorActionPreference='Stop'
$stage='V10 inherited extraction and conversion';$dest=$null
function Inflate([byte[]]$b,[int]$expected) {
 if($b.Length -lt 6 -or $b[0] -ne 120){throw 'Not a supported zlib stream'}
 if($expected -lt 0 -or $expected -gt 64MB){throw 'Resource exceeds 64 MB safety limit'}
 $ms=New-Object IO.MemoryStream(,$b)
 $ms.Position=2
 $ds=New-Object IO.Compression.DeflateStream($ms,[IO.Compression.CompressionMode]::Decompress)
 try {
  $out=New-Object byte[] $expected; $pos=0
  while($pos -lt $expected){$n=$ds.Read($out,$pos,$expected-$pos); if($n -eq 0){break}; $pos+=$n}
  if($pos -ne $expected -or $ds.ReadByte() -ne -1){throw 'Decompressed size mismatch'}
  return ,$out
 } finally {$ds.Dispose();$ms.Dispose()}
}
try {
 $root=$null
 foreach($drive in (Get-PSDrive -PSProvider FileSystem)){
  $candidate=Join-Path $drive.Root 'XboxGames\FINAL FANTASY XIII\Content'
  if(Test-Path -LiteralPath (Join-Path $candidate 'white_data\sys\filelistu.win32.bin')){$root=$candidate;break}
 }
 if(!$root){throw 'Game installation not found automatically'}
 if(!$root){throw 'No game folder selected'}
 $root=$root.Trim('"'); if(Test-Path -LiteralPath $root -PathType Leaf){$root=Split-Path -LiteralPath $root}
 if(Test-Path -LiteralPath (Join-Path $root 'white_data')){$root=Join-Path $root 'white_data'}
 $dest=Join-Path ([Environment]::GetFolderPath('Desktop')) ('FFXIII_V31_'+[DateTime]::Now.ToString('yyyyMMdd_HHmmss'))
 New-Item -ItemType Directory -Path $dest | Out-Null
 $rows=New-Object 'System.Collections.Generic.List[object]'
 foreach($pair in @(@('filelistu.win32.bin','white_imgu.win32.bin'),@('filelist_scru.win32.bin','white_scru.win32.bin'))){
  $b=[IO.File]::ReadAllBytes((Join-Path $root ('sys\'+$pair[0])))
  $a=[BitConverter]::ToUInt32($b,0);$c=[BitConverter]::ToUInt32($b,4);$count=[BitConverter]::ToUInt32($b,8)
  if($a -gt $c -or $c -gt $b.Length -or ($c-$a)%12){throw 'Invalid index table'}
  $before=$rows.Count
  for($i=$a;$i -lt $c;$i+=12){
   $u=[BitConverter]::ToUInt32($b,$i);$s=[BitConverter]::ToUInt32($b,$i+4);$o=[BitConverter]::ToUInt32($b,$i+8)
   if([long]$c+$o+$s -gt $b.Length -or $s -lt 6){throw 'Invalid index block'}
   $chunk=New-Object byte[] $s;[Array]::Copy($b,[long]$c+$o,$chunk,0,$s)
   $raw=Inflate $chunk $u
   foreach($line in ([Text.Encoding]::ASCII.GetString($raw).Split([char]0))){
    if(!$line -or $line -eq 'end'){continue};$f=$line.Split(':',4);if($f.Count -ne 4){throw 'Invalid asset record'}
    $rows.Add([pscustomobject]@{ID=$rows.Count;Archive=$pair[1];Sector=[Convert]::ToInt64($f[0],16);RawSize=[Convert]::ToInt64($f[1],16);PackedSize=[Convert]::ToInt64($f[2],16);Path=$f[3]})
   }
  }
  Write-Host "$($pair[0]): decoded $($rows.Count-$before) records; header count $count"
 }
 $rows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Asset_Catalogue.csv')
 Write-Host "Catalogue saved to $dest"
 $selected=@($rows | Where-Object {$_.Path -match '^(chr/pc/c001/|mot/pc/sk_c001[^/]*/)'} | Sort-Object ID)
 $selected | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Selected_Assets.csv')
 $log=Join-Path $dest 'Extraction_Report.txt'
 Set-Content -LiteralPath $log -Value "FFXIII automatic extraction - c001 candidate assets"
 $success=0;$failed=0
 foreach($item in $selected){
  $idx=$item.ID
  for($attempt=1;$attempt -le 3;$attempt++){
  try {
   $r=$rows[$idx];if($r.RawSize -gt 64MB -or $r.PackedSize -gt 64MB){throw 'Asset exceeds safety limit'}
   $used=(Get-ChildItem -LiteralPath $dest -File | Measure-Object Length -Sum).Sum
   if($used+$r.RawSize -gt 490000000){throw '500 MB output limit reached'}
   $fs=[IO.File]::OpenRead((Join-Path $root ('sys\'+$r.Archive)))
   try {
    $off=[long]$r.Sector*2048;if($off+$r.PackedSize -gt $fs.Length){throw 'Archive offset outside file'}
    $fs.Position=$off;$buf=New-Object byte[] $r.PackedSize;$pos=0
    while($pos -lt $buf.Length){$n=$fs.Read($buf,$pos,$buf.Length-$pos);if(!$n){throw 'Unexpected end of archive'};$pos+=$n}
   } finally {$fs.Dispose()}
   if($r.PackedSize -eq $r.RawSize){$data=$buf}else{$data=Inflate $buf $r.RawSize}
   $name=('{0}_{1}' -f $idx,([IO.Path]::GetFileName($r.Path) -replace '[^a-zA-Z0-9._-]','_'))
   [IO.File]::WriteAllBytes((Join-Path $dest $name),$data)
   $success++
   $msg="Extracted $name ($($data.Length) bytes)"
   Write-Host $msg; Add-Content -LiteralPath $log -Value $msg
   break
  } catch {$msg="ID $idx attempt $attempt : $($_.Exception.Message)"; Write-Warning $msg; Add-Content -LiteralPath $log -Value $msg; if($attempt -eq 3){$failed++}else{Start-Sleep -Seconds 2}}
  }
 }
 $msg="Selected: $($selected.Count); extracted: $success; failed: $failed"
 Write-Host $msg; Add-Content -LiteralPath $log -Value $msg

 if($failed -ne 0 -or $success -ne 3){throw 'Selected asset extraction incomplete'}
 # GTEX texture conversion: format 0x18 is a BC1 candidate, validated by block size.
 Add-Type -AssemblyName System.Drawing
 function BE16($b,$i){return ([int]$b[$i]*256+[int]$b[$i+1])}
 function BE32($b,$i){return ([long]$b[$i]*16777216+[long]$b[$i+1]*65536+[long]$b[$i+2]*256+[long]$b[$i+3])}
 function RGB565([int]$v){return [Drawing.Color]::FromArgb(255,[int]([math]::Floor((($v -shr 11)-band 31)*255/31)),[int]([math]::Floor((($v -shr 5)-band 63)*255/63)),[int]([math]::Floor(($v-band 31)*255/31)))}
 function Mix($a,$b,$x,$y,$d){return [Drawing.Color]::FromArgb(255,[int][math]::Floor(($a.R*$x+$b.R*$y)/$d),[int][math]::Floor(($a.G*$x+$b.G*$y)/$d),[int][math]::Floor(($a.B*$x+$b.B*$y)/$d))}
 $trb=Join-Path $dest '1_c001.win32.trb';$img=Join-Path $dest '0_c001.win32.imgb'
 if(!(Test-Path -LiteralPath $trb) -or !(Test-Path -LiteralPath $img)){throw 'Required character files missing'}
 $t=[IO.File]::ReadAllBytes($trb);$a=[IO.File]::ReadAllBytes($img)
 $tex=New-Object 'System.Collections.Generic.List[object]';$out=Join-Path $dest 'Textures';New-Item -ItemType Directory -Path $out | Out-Null
 $full=Join-Path $dest 'Full_Textures';New-Item -ItemType Directory -Path $full | Out-Null
 $text=[Text.Encoding]::ASCII.GetString($t)
 foreach($m in [regex]::Matches($text,'GTEX')){
  $p=$m.Index;if($p+32 -gt $t.Length){continue}
  $fmt=$t[$p+6];$w=BE16 $t ($p+10);$h=BE16 $t ($p+12);$off=BE32 $t ($p+24);$size=BE32 $t ($p+28);$status='Unsupported format';$name=''
  if($fmt -eq 3 -and $w -gt 0 -and $h -gt 0 -and $w -le 256 -and $h -le 256 -and $size -eq ($w*$h*4) -and $off+$size -le $a.Length){
   $bmp=$null
   try {
    $bmp=New-Object Drawing.Bitmap($w,$h)
    for($y=0;$y -lt $h;$y++){for($x=0;$x -lt $w;$x++){
     $q=[int]($off+4*($y*$w+$x));$bmp.SetPixel($x,$y,[Drawing.Color]::FromArgb([int]$a[$q+3],[int]$a[$q+2],[int]$a[$q+1],[int]$a[$q]))
    }}
    $name=('texture_{0:X6}_BGRA_candidate.png' -f $p);$bmp.Save((Join-Path $out $name),[Drawing.Imaging.ImageFormat]::Png);$bmp.Save((Join-Path $full $name),[Drawing.Imaging.ImageFormat]::Png);$status='Raw BGRA candidate; channel order unverified'
   }catch{$status=$_.Exception.Message}finally{if($bmp){$bmp.Dispose()}}
  } elseif($fmt -eq 24 -and $w -gt 0 -and $h -gt 0 -and $w -le 4096 -and $h -le 4096 -and $size -eq ([math]::Ceiling($w/4)*[math]::Ceiling($h/4)*8) -and $off+$size -le $a.Length){
   $bmp=$null;$small=$null;$g=$null
   try {
    $bmp=New-Object Drawing.Bitmap($w,$h);$q=[int]$off
    for($y=0;$y -lt $h;$y+=4){for($x=0;$x -lt $w;$x+=4){
     $v0=[BitConverter]::ToUInt16($a,$q);$v1=[BitConverter]::ToUInt16($a,$q+2);$bits=[BitConverter]::ToUInt32($a,$q+4);$q+=8
     $c0=RGB565 $v0;$c1=RGB565 $v1
     if($v0 -gt $v1){$colors=@($c0,$c1,(Mix $c0 $c1 2 1 3),(Mix $c0 $c1 1 2 3))}else{$colors=@($c0,$c1,(Mix $c0 $c1 1 1 2),[Drawing.Color]::FromArgb(0,0,0,0))}
     for($j=0;$j -lt 4;$j++){for($k=0;$k -lt 4;$k++){if($x+$k -lt $w -and $y+$j -lt $h){$bmp.SetPixel($x+$k,$y+$j,$colors[($bits -shr (2*(4*$j+$k)))-band 3])}}}
    }}
    $bmp.Save((Join-Path $full ('texture_{0:X6}.png' -f $p)),[Drawing.Imaging.ImageFormat]::Png)
    $largest=[math]::Max([int]$w,[int]$h)
    $nw=[math]::Max(1,[int][math]::Round(256.0*$w/$largest));$nh=[math]::Max(1,[int][math]::Round(256.0*$h/$largest))
    if($largest -le 256){$nw=[int]$w;$nh=[int]$h}
    $small=New-Object Drawing.Bitmap($nw,$nh);$g=[Drawing.Graphics]::FromImage($small)
    $g.CompositingMode=[Drawing.Drawing2D.CompositingMode]::SourceCopy
    $g.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.DrawImage($bmp,0,0,$nw,$nh)
    if($small.Width -ne $nw -or $small.Height -ne $nh){throw 'Unexpected preview dimensions'}
    $name=('texture_{0:X6}.png' -f $p);$small.Save((Join-Path $out $name),[Drawing.Imaging.ImageFormat]::Png);$status='BC1 candidate preview';Write-Host "Converted $name"
   }catch{$status=$_.Exception.Message}finally{if($g){$g.Dispose()};if($small){$small.Dispose()};if($bmp){$bmp.Dispose()}}
  }
  $tex.Add([pscustomobject]@{Header=$p;Format=$fmt;Width=$w;Height=$h;Offset=$off;Size=$size;Status=$status;Preview=$name})
 }
 $tex | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Texture_Report.csv')
 $resources=foreach($file in Get-ChildItem -LiteralPath $dest -File | Where-Object {$_.Extension -in '.trb','.bin'}){
  $bytes=[IO.File]::ReadAllBytes($file.FullName);$str=[Text.Encoding]::ASCII.GetString($bytes)
  foreach($match in [regex]::Matches($str,'SEDB[ -~]{4}|GTEX|WPD[ -~]')){[pscustomobject]@{File=$file.Name;Offset=$match.Index;Signature=$match.Value}}
 }
 # Collect resource headers for future geometry decoding; no fabricated mesh export.
 $headers=foreach($m in [regex]::Matches($text,'SEDB')){
  $p=$m.Index;$n=[math]::Min(96,$t.Length-$p)
  [pscustomobject]@{Offset=$p;Signature=[Text.Encoding]::ASCII.GetString($t,$p,[math]::Min(8,$n));HeaderHex=[BitConverter]::ToString($t,$p,$n)}
 }
 $headers | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Geometry_Headers.csv')
 # Export bounded resource spans, not guessed mesh geometry.
 $parts=Join-Path $dest 'Resource_Parts';New-Item -ItemType Directory -Path $parts | Out-Null
 $hits=@([regex]::Matches($text,'SEDB'))
 $partRows=for($i=1;$i -lt $hits.Count;$i++){
  $p=$hits[$i].Index;if($p+20 -gt $t.Length){continue}
  $end=$t.Length;if($i+1 -lt $hits.Count){$end=$hits[$i+1].Index}
  $span=$end-$p;$declared=[BitConverter]::ToUInt32($t,$p+16)
  $sig=[Text.Encoding]::ASCII.GetString($t,$p+4,4).Trim([char]0).Trim() -replace '[^a-zA-Z0-9]','_'
  $n=$span;$status='Physical span only; logical resource size unverified'
  if($declared -ge 20 -and $declared -le $span){$n=[int]$declared;$status='Declared size fits physical span'}
  $name=('{0:X6}_{1}.bin' -f $p,$sig);$part=New-Object byte[] $n
  [Array]::Copy($t,$p,$part,0,$n);[IO.File]::WriteAllBytes((Join-Path $parts $name),$part)
  [pscustomobject]@{Offset=$p;Type=$sig;DeclaredSize=$declared;PhysicalSpan=$span;ExportedSize=$n;File=$name;Status=$status}
 }
 $partRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Resource_Parts.csv')
 $quality=foreach($file in Get-ChildItem -LiteralPath $out -Filter '*.png'){
  $bmp=New-Object Drawing.Bitmap($file.FullName)
  try {$colors=New-Object 'System.Collections.Generic.HashSet[int]';$visible=0
   for($y=0;$y -lt $bmp.Height;$y++){for($x=0;$x -lt $bmp.Width;$x++){$c=$bmp.GetPixel($x,$y);[void]$colors.Add($c.ToArgb());if($c.A -gt 0){$visible++}}}
   [pscustomobject]@{File=$file.Name;Width=$bmp.Width;Height=$bmp.Height;UniqueColors=$colors.Count;VisiblePixels=$visible;Review=($colors.Count -le 1 -or $visible -eq 0)}
  }finally{$bmp.Dispose()}
 }
 $quality | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Texture_Quality.csv')
 $resources | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Resource_Signatures.csv')
 Add-Content -LiteralPath $log -Value "GTEX headers: $($tex.Count); previews: $(@($tex | Where-Object {$_.Preview}).Count). V5 explicit floating-point resize; BC1 and BGRA interpretations experimental. Resource spans exported; mesh and animation conversion not implemented."
 Compress-Archive -Path (Join-Path $out '*.png') -DestinationPath (Join-Path $dest 'Textures.zip') -Force

 # WRB mesh stream inspection: big-endian chunk headers, bounded reads.
 function BE32([byte[]]$b,[int]$p){return [long]$b[$p]*16777216+[long]$b[$p+1]*65536+[long]$b[$p+2]*256+[long]$b[$p+3]}
 function BE16([byte[]]$b,[int]$p){return [int]$b[$p]*256+[int]$b[$p+1]}
 $meshRows=New-Object 'System.Collections.Generic.List[object]'
 $streamRows=New-Object 'System.Collections.Generic.List[object]'
 $geo=Join-Path $dest 'Geometry';New-Item -ItemType Directory -Path $geo | Out-Null
 foreach($part in Get-ChildItem -LiteralPath $parts -File | Where-Object {$_.Name -match '_wrb\.bin$|_SKL\.bin$'}){
  Copy-Item -LiteralPath $part.FullName -Destination $geo
  if($part.Name -notmatch '_wrb\.bin$'){continue}
  $b=[IO.File]::ReadAllBytes($part.FullName);$str=[Text.Encoding]::ASCII.GetString($b)
  foreach($m in [regex]::Matches($str,'MESH')){
   $p=$m.Index;if($p+32 -gt $b.Length){continue};$span=BE32 $b ($p+12)
   if($span -lt 32 -or $p+$span -gt $b.Length -or $span%16){continue}
   $q=$p+32;$end=$p+$span;$name='';$streams=0
   while($q+16 -le $end){
    $tag=[Text.Encoding]::ASCII.GetString($b,$q,4).Trim([char]0);$n=BE32 $b ($q+8);$pad=BE32 $b ($q+12)
    if($n -lt 16 -or $pad -lt $n -or $q+$pad -gt $end){break}
    if($tag -eq 'STR'){$name=[Text.Encoding]::ASCII.GetString($b,$q+16,[int]($n-16)).Trim([char]0)}
    if($tag -eq 'STMS' -and $n -ge 32){
     $streams++;$fields=BE32 $b ($q+16);$count=BE32 $b ($q+20);$stride=BE32 $b ($q+24)
     $data=$q+32+16*$fields;$valid=($fields -le 32 -and $count -gt 0 -and $stride -gt 0 -and $data+$count*$stride -le $q+$n)
     $file='';$max=-1
     if($valid){$len=[int]($count*$stride);$raw=New-Object byte[] $len;[Array]::Copy($b,[int]$data,$raw,0,$len);$file=('mesh_{0:X6}_stream{1}.bin' -f $p,$streams);[IO.File]::WriteAllBytes((Join-Path $geo $file),$raw)
      if($stride -eq 2){for($j=0;$j -lt $len;$j+=2){$max=[math]::Max($max,(BE16 $raw $j))}}
     }
     $streamRows.Add([pscustomobject]@{MeshOffset=$p;Name=$name;StreamOffset=$q;Fields=$fields;Count=$count;Stride=$stride;DataOffset=$data;BoundsValid=$valid;MaxUInt16=$max;File=$file;HeaderHex=[BitConverter]::ToString($b,$q,[int][math]::Min(160,$n))})
    }
    $q+=$pad
   }
   $meshRows.Add([pscustomobject]@{Offset=$p;Span=$span;Name=$name;Streams=$streams;ParsedUntil=$q})
  }
 }
 $meshRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Mesh_Chunks.csv')
 $streamRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'Mesh_Streams.csv')
 Add-Content -LiteralPath $log -Value "Raw extraction: $($meshRows.Count) candidate mesh chunks; $($streamRows.Count) stream headers. Raw streams exported when bounds pass. Raw stream stage complete."
 Compress-Archive -Path (Join-Path $geo '*') -DestinationPath (Join-Path $dest 'Geometry.zip') -Force

 # V7: export actual indexed geometry in normalized packed coordinate units.
 function SignedBE16([byte[]]$b,[int]$p){$v=BE16 $b $p;if($v -ge 32768){return ($v-65536)};return $v}
 $obj=Join-Path $dest 'c001_packed.obj'
 $writer=New-Object IO.StreamWriter($obj,$false,[Text.Encoding]::ASCII)
 $culture=[Globalization.CultureInfo]::InvariantCulture
 $base=1;$meshStatus=@()
 try {
  $writer.WriteLine('# Packed signed BE16 positions; common scale assumed; no UV or skinning')
  foreach($group in ($streamRows | Group-Object MeshOffset)){
   $i=@($group.Group | Where-Object {$_.Stride -eq 2 -and $_.BoundsValid})
   $v=@($group.Group | Where-Object {$_.Stride -ge 6 -and $_.BoundsValid})
   if($i.Count -ne 1 -or $v.Count -ne 1){continue}
   $i=$i[0];$v=$v[0];$ib=[IO.File]::ReadAllBytes((Join-Path $geo $i.File));$vb=[IO.File]::ReadAllBytes((Join-Path $geo $v.File))
   if($i.Count%3 -ne 0 -or $i.MaxUInt16 -ge $v.Count){throw 'Invalid triangle index buffer'}
   $writer.WriteLine(('o {0}_{1}' -f $v.Name,$v.MeshOffset))
   for($j=0;$j -lt $v.Count;$j++){
    $q=$j*$v.Stride;$x=(SignedBE16 $vb $q)/32767.0;$y=(SignedBE16 $vb ($q+2))/32767.0;$z=(SignedBE16 $vb ($q+4))/32767.0
    $writer.WriteLine([string]::Format($culture,'v {0:F7} {1:F7} {2:F7}',$x,$y,$z))
   }
   for($j=0;$j -lt $ib.Length;$j+=6){$a0=$base+(BE16 $ib $j);$a1=$base+(BE16 $ib ($j+2));$a2=$base+(BE16 $ib ($j+4));$writer.WriteLine("f $a0 $a1 $a2")}
   $base+=$v.Count
   $meshStatus += [pscustomobject]@{Name=$v.Name;Vertices=$v.Count;Triangles=$i.Count/3;IndexBounds='PASS';Position='Packed BE16; scale unverified'}
  }
 } finally {$writer.Dispose()}
 $meshStatus | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'OBJ_Report.csv')
 if(!$meshStatus.Count){throw 'No mesh exported'}
 Add-Content -LiteralPath $log -Value "V7: $($meshStatus.Count) OBJ groups exported; index bounds verified. Position scale, UV, texture channel order, skeleton and animation remain unverified. No PS2 executable."
 Compress-Archive -Path (Join-Path $full '*.png') -DestinationPath (Join-Path $dest 'Full_Textures.zip') -Force

 # V8: decode candidate half-float UV fields by semantic descriptor, not fixed stride.
 function HalfBE([byte[]]$b,[int]$p){
  $h=BE16 $b $p;$sign=1;if($h -band 32768){$sign=-1};$e=($h -shr 10)-band 31;$m=$h-band 1023
  if($e -eq 31){throw 'Nonfinite half float'}
  if($e -eq 0){return ($sign*[math]::Pow(2,-14)*$m/1024.0)}
  return ($sign*[math]::Pow(2,$e-15)*(1+$m/1024.0))
 }
 $uvReport=@();$uvObj=Join-Path $dest 'c001_uv_candidate.obj';$uw=New-Object IO.StreamWriter($uvObj,$false,[Text.Encoding]::ASCII);$base=1
 try {
  $uw.WriteLine('# Candidate packed positions and half-float UV; no verified material binding')
  foreach($group in ($streamRows | Group-Object MeshOffset)){
   $i=@($group.Group | Where-Object {$_.Stride -eq 2 -and $_.BoundsValid});$v=@($group.Group | Where-Object {$_.Stride -ge 6 -and $_.BoundsValid})
   if($i.Count -ne 1 -or $v.Count -ne 1){throw 'Missing mesh stream'}
   $i=$i[0];$v=$v[0];$vb=[IO.File]::ReadAllBytes((Join-Path $geo $v.File));$ib=[IO.File]::ReadAllBytes((Join-Path $geo $i.File))
   $hdr=[byte[]]@($v.HeaderHex.Split('-') | ForEach-Object {[Convert]::ToByte($_,16)});$uv=-1
   for($k=0;$k -lt $v.Fields;$k++){$d=32+16*$k;if($d+16 -le $hdr.Length -and (BE16 $hdr ($d+12)) -eq 8 -and (BE32 $hdr ($d+4)) -eq 2){$uv=BE32 $hdr $d}}
   if($uv -lt 0 -or $uv+4 -gt $v.Stride){throw 'UV descriptor absent or invalid'}
   $uw.WriteLine(('o {0}_{1}' -f $v.Name,$v.MeshOffset));$min=1e30;$max=-1e30
   for($j=0;$j -lt $v.Count;$j++){
    $q=$j*$v.Stride;$uw.WriteLine([string]::Format($culture,'v {0:F7} {1:F7} {2:F7}',((SignedBE16 $vb $q)/32767.0),((SignedBE16 $vb ($q+2))/32767.0),((SignedBE16 $vb ($q+4))/32767.0)))
    $u=HalfBE $vb ($q+$uv);$vv=HalfBE $vb ($q+$uv+2);$min=[math]::Min($min,[math]::Min($u,$vv));$max=[math]::Max($max,[math]::Max($u,$vv));$uw.WriteLine([string]::Format($culture,'vt {0:F7} {1:F7}',$u,(1-$vv)))
   }
   if($i.Count%3 -ne 0 -or $i.MaxUInt16 -ge $v.Count){throw 'Invalid indices'}
   for($j=0;$j -lt $ib.Length;$j+=6){$aa=$base+(BE16 $ib $j);$bb=$base+(BE16 $ib ($j+2));$cc=$base+(BE16 $ib ($j+4));$uw.WriteLine("f $aa/$aa $bb/$bb $cc/$cc")}
   $base+=$v.Count;$uvReport += [pscustomobject]@{Mesh=$v.Name;Vertices=$v.Count;UVOffset=$uv;Min=$min;Max=$max;Status='Finite half-float candidate; V flipped for OBJ; visual verification pending'}
  }
 } finally {$uw.Dispose()}
 $uvReport | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'UV_Report.csv')
 # Export original compressed texture blocks losslessly for independent decoder checks.
 $rawTex=Join-Path $dest 'Raw_Textures';New-Item -ItemType Directory -Path $rawTex | Out-Null
 foreach($r in $tex){if($r.Offset+$r.Size -gt $a.Length){throw 'Texture bounds invalid'};$block=New-Object byte[] $r.Size;[Array]::Copy($a,[long]$r.Offset,$block,0,[long]$r.Size);[IO.File]::WriteAllBytes((Join-Path $rawTex ('{0:X6}_fmt{1}.bin' -f $r.Header,$r.Format)),$block)}
 Compress-Archive -Path (Join-Path $rawTex '*') -DestinationPath (Join-Path $dest 'Raw_Textures.zip') -Force
 Add-Content -LiteralPath $log -Value "V8: $($uvReport.Count) UV candidate groups; original texture blocks preserved. Material mapping, position scale, skeleton, animation and PS2 engine not verified."

 # V9: derive area-weighted normals from exported triangles; neutral materials only.
 $normalObj=Join-Path $dest 'c001_normals_candidate.obj'
 $mtl=Join-Path $dest 'c001_neutral.mtl'
 [IO.File]::WriteAllText($mtl,"newmtl neutral`r`nKd 0.75 0.75 0.75`r`nKa 0.15 0.15 0.15`r`nillum 1`r`n")
 $verts=New-Object 'System.Collections.Generic.List[double[]]'
 $faces=New-Object 'System.Collections.Generic.List[int[]]'
 $lines=[IO.File]::ReadAllLines($uvObj)
 foreach($line in $lines){
  if($line.StartsWith('v ')){$t=$line.Split(' ');$verts.Add([double[]]@([double]::Parse($t[1],$culture),[double]::Parse($t[2],$culture),[double]::Parse($t[3],$culture)))}
  if($line.StartsWith('f ')){$t=$line.Split(' ');$faces.Add([int[]]@(([int]($t[1].Split('/')[0])-1),([int]($t[2].Split('/')[0])-1),([int]($t[3].Split('/')[0])-1)))}
 }
 $nx=New-Object double[] $verts.Count;$ny=New-Object double[] $verts.Count;$nz=New-Object double[] $verts.Count;$deg=0
 foreach($f in $faces){
  $a0=$verts[$f[0]];$b0=$verts[$f[1]];$c0=$verts[$f[2]]
  $ux=$b0[0]-$a0[0];$uy=$b0[1]-$a0[1];$uz=$b0[2]-$a0[2];$vx=$c0[0]-$a0[0];$vy=$c0[1]-$a0[1];$vz=$c0[2]-$a0[2]
  $xx=$uy*$vz-$uz*$vy;$yy=$uz*$vx-$ux*$vz;$zz=$ux*$vy-$uy*$vx
  if($xx*$xx+$yy*$yy+$zz*$zz -lt 1e-24){$deg++;continue}
  foreach($idx in $f){$nx[$idx]+=$xx;$ny[$idx]+=$yy;$nz[$idx]+=$zz}
 }
 $nw=New-Object IO.StreamWriter($normalObj,$false,[Text.Encoding]::ASCII);$zero=0
 try{
  $nw.WriteLine('mtllib c001_neutral.mtl');$nw.WriteLine('usemtl neutral')
  foreach($line in $lines){if($line.StartsWith('v ') -or $line.StartsWith('vt ')){$nw.WriteLine($line)}}
  for($j=0;$j -lt $verts.Count;$j++){$len=[math]::Sqrt($nx[$j]*$nx[$j]+$ny[$j]*$ny[$j]+$nz[$j]*$nz[$j]);if($len -lt 1e-12){$zero++;$nw.WriteLine('vn 0 1 0')}else{$nw.WriteLine([string]::Format($culture,'vn {0:F8} {1:F8} {2:F8}',($nx[$j]/$len),($ny[$j]/$len),($nz[$j]/$len)))}}
  foreach($line in $lines){if($line.StartsWith('o ')){$nw.WriteLine($line);$nw.WriteLine('usemtl neutral')}elseif($line.StartsWith('f ')){$t=$line.Split(' ');$tokens=@();foreach($k in 1..3){$tokens+=($t[$k]+'/'+$t[$k].Split('/')[0])};$nw.WriteLine('f '+($tokens -join ' '))}}
 }finally{$nw.Dispose()}
 # Validate payload sizes and exported image dimensions, not semantic color correctness.
 $checks=foreach($r in $tex){$expected=0;if($r.Format -eq 24){$expected=[math]::Ceiling($r.Width/4.0)*[math]::Ceiling($r.Height/4.0)*8}elseif($r.Format -eq 3){$expected=[long]$r.Width*$r.Height*4};$ok=$false;if($r.Preview -and (Test-Path (Join-Path $full $r.Preview))){$im=[Drawing.Image]::FromFile((Join-Path $full $r.Preview));try{$ok=($im.Width -eq $r.Width -and $im.Height -eq $r.Height)}finally{$im.Dispose()}};[pscustomobject]@{Header=$r.Header;ExpectedBytes=$expected;ActualBytes=$r.Size;SizeMatch=($expected -gt 0 -and $expected -eq $r.Size);ImageDimensionsMatch=$ok;ColorVerified=$false}}
 $checks | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V9_Texture_Validation.csv')
 # Orthographic wireframe preview of candidate geometry, not a verified character render.
 $bmp=New-Object Drawing.Bitmap(768,768);$g=[Drawing.Graphics]::FromImage($bmp);$pen=New-Object Drawing.Pen([Drawing.Color]::FromArgb(100,30,60,90),1)
 try{$g.Clear([Drawing.Color]::White);$scale=340.0;foreach($f in $faces){$pts=New-Object 'Drawing.PointF[]' 3;for($k=0;$k -lt 3;$k++){$pt=$verts[$f[$k]];$pts[$k]=New-Object Drawing.PointF([single](384+$scale*$pt[0]),[single](384-$scale*$pt[1]))};$g.DrawPolygon($pen,$pts)};$bmp.Save((Join-Path $dest 'V9_Wireframe.png'),[Drawing.Imaging.ImageFormat]::Png)}finally{$pen.Dispose();$g.Dispose();$bmp.Dispose()}
 Add-Content -LiteralPath $log -Value "V9: $($verts.Count) vertices; $($faces.Count) triangles; $deg degenerate triangles; $zero fallback normals. Neutral material only. Texture size checks do not prove color correctness."
 if($checks.Count -ne 29 -or @($checks | Where-Object {!$_.SizeMatch -or !$_.ImageDimensionsMatch}).Count -ne 0){throw 'Texture validation failed'}
 # V10: depth-tested solid preview, exact duplicate face removal and PS2-size texture candidates.
 Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
public static class FFXPreview10 {
 public static void Render(double[][] v,int[][] f,string path,double angle) {
  const int N=768; double[] z=new double[N*N]; for(int i=0;i<z.Length;i++)z[i]=double.NegativeInfinity;
  double[][] p=new double[v.Length][]; double c=Math.Cos(angle),s=Math.Sin(angle),loX=1e9,hiX=-1e9,loY=1e9,hiY=-1e9;
  for(int i=0;i<v.Length;i++){double x=c*v[i][0]+s*v[i][2],y=v[i][1],d=-s*v[i][0]+c*v[i][2];p[i]=new double[]{x,y,d};loX=Math.Min(loX,x);hiX=Math.Max(hiX,x);loY=Math.Min(loY,y);hiY=Math.Max(hiY,y);}
  double scale=680/Math.Max(1e-9,Math.Max(hiX-loX,hiY-loY));
  foreach(double[] q in p){q[0]=384+(q[0]-(loX+hiX)/2)*scale;q[1]=384-(q[1]-(loY+hiY)/2)*scale;}
  using(Bitmap b=new Bitmap(N,N)){using(Graphics g=Graphics.FromImage(b))g.Clear(Color.FromArgb(235,239,244));
   foreach(int[] t in f){double[] a=p[t[0]],d=p[t[1]],e=p[t[2]];double ux=d[0]-a[0],uy=d[1]-a[1],vx=e[0]-a[0],vy=e[1]-a[1],det=ux*vy-uy*vx;if(Math.Abs(det)<1e-9)continue;
    double uz=(d[2]-a[2])*scale,vz=(e[2]-a[2])*scale,nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=det;double len=Math.Sqrt(nx*nx+ny*ny+nz*nz);double light=Math.Abs((nx*.3-ny*.4+nz*.866)/len);int shade=(int)(65+165*Math.Min(1,light));Color col=Color.FromArgb(shade,shade,Math.Min(255,shade+12));
    int x0=Math.Max(0,(int)Math.Floor(Math.Min(a[0],Math.Min(d[0],e[0])))),x1=Math.Min(N-1,(int)Math.Ceiling(Math.Max(a[0],Math.Max(d[0],e[0]))));int y0=Math.Max(0,(int)Math.Floor(Math.Min(a[1],Math.Min(d[1],e[1])))),y1=Math.Min(N-1,(int)Math.Ceiling(Math.Max(a[1],Math.Max(d[1],e[1]))));
    for(int y=y0;y<=y1;y++)for(int x=x0;x<=x1;x++){double dx=x+.5-a[0],dy=y+.5-a[1],u=(dx*vy-dy*vx)/det,w=(ux*dy-uy*dx)/det;if(u<0||w<0||u+w>1)continue;double depth=a[2]+u*(d[2]-a[2])+w*(e[2]-a[2]);int k=y*N+x;if(depth>z[k]){z[k]=depth;b.SetPixel(x,y,col);}}
   }b.Save(path,System.Drawing.Imaging.ImageFormat.Png);
  }
 }
}
'@
 $seen=New-Object 'System.Collections.Generic.HashSet[string]';$clean=New-Object 'System.Collections.Generic.List[int[]]';$removed=0
 $cw=New-Object IO.StreamWriter((Join-Path $dest 'c001_clean_candidate.obj'),$false,[Text.Encoding]::ASCII)
 try {foreach($line in [IO.File]::ReadLines($normalObj)){if($line.StartsWith('f ')){$ids=@($line.Split(' ')[1..3] | ForEach-Object {[int]($_.Split('/')[0])-1});$key=($ids -join ',');if(!$seen.Add($key)){$removed++;continue};$clean.Add([int[]]$ids)};$cw.WriteLine($line)}}finally{$cw.Dispose()}
 [FFXPreview10]::Render($verts.ToArray(),$clean.ToArray(),(Join-Path $dest 'V10_Solid_Front.png'),0)
 [FFXPreview10]::Render($verts.ToArray(),$clean.ToArray(),(Join-Path $dest 'V10_Solid_ThreeQuarter.png'),0.65)
 $ps2=Join-Path $dest 'PS2_Texture_Candidates';New-Item -ItemType Directory -Path $ps2 | Out-Null
 $resizeReport=foreach($r in $tex){$src=Join-Path $full $r.Preview;$im=[Drawing.Image]::FromFile($src);try{$ratio=[math]::Min(1.0,256.0/[math]::Max($im.Width,$im.Height));$ww=[math]::Max(1,[int][math]::Round($im.Width*$ratio));$hh=[math]::Max(1,[int][math]::Round($im.Height*$ratio));$small=New-Object Drawing.Bitmap($im,$ww,$hh);try{$small.Save((Join-Path $ps2 $r.Preview),[Drawing.Imaging.ImageFormat]::Png)}finally{$small.Dispose()};[pscustomobject]@{File=$r.Preview;Width=$ww;Height=$hh;OriginalWidth=$im.Width;OriginalHeight=$im.Height;Status='PNG candidate; not GS texture; colors unverified'}}finally{$im.Dispose()}}
 $resizeReport | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V10_Texture_Resize.csv')
 Compress-Archive -Path (Join-Path $ps2 '*.png') -DestinationPath (Join-Path $dest 'V10_Texture_Candidates.zip') -Force
 Add-Content -LiteralPath $log -Value "V10: $removed exact ordered duplicate faces removed; $($clean.Count) retained; two depth-tested neutral previews; $($resizeReport.Count) resized PNG candidates. Original materials, colors, skeleton and native PS2 conversion unresolved."

 # V11: linear GS upload candidates and lossless DDS wrappers for independent decoding.
 $stage='V11 texture export';$native=Join-Path $dest 'V11_GS_Linear';New-Item -ItemType Directory -Path $native | Out-Null
 $dds=Join-Path $dest 'V11_DDS';New-Item -ItemType Directory -Path $dds | Out-Null
 $nativeRows=foreach($r in $tex){
  $stem=[IO.Path]::GetFileNameWithoutExtension($r.Preview)
  $target=Join-Path $dds ($stem+'.dds');$bw=New-Object IO.BinaryWriter([IO.File]::Create($target))
  try{
   $bw.Write([uint32]0x20534444);$bw.Write([uint32]124)
   if($r.Format -eq 24){$bw.Write([uint32]0x81007)}else{$bw.Write([uint32]0x100F)}
   $bw.Write([uint32]$r.Height);$bw.Write([uint32]$r.Width)
   if($r.Format -eq 24){$bw.Write([uint32]$r.Size)}else{$bw.Write([uint32]($r.Width*4))}
   1..13 | ForEach-Object {$bw.Write([uint32]0)}
   $bw.Write([uint32]32)
   if($r.Format -eq 24){$bw.Write([uint32]4);$bw.Write([uint32]0x31545844);1..5 | ForEach-Object {$bw.Write([uint32]0)}}else{
    $bw.Write([uint32]0x41);$bw.Write([uint32]0);$bw.Write([uint32]32);$bw.Write([uint32]0x00ff0000);$bw.Write([uint32]0x0000ff00);$bw.Write([uint32]0x000000ff);$bw.Write([uint32]4278190080)
   }
   $bw.Write([uint32]0x1000);1..4 | ForEach-Object {$bw.Write([uint32]0)}
   $bw.Write($a,[int]$r.Offset,[int]$r.Size)
  }finally{$bw.Dispose()}
  if((Get-Item $target).Length -ne (128+$r.Size)){throw 'DDS length mismatch'}
  $im=New-Object Drawing.Bitmap((Join-Path $ps2 $r.Preview));$path=Join-Path $native ($stem+'.rgba32')
  try{
   $bytes=New-Object byte[] ($im.Width*$im.Height*4);$q=0
   for($y=0;$y -lt $im.Height;$y++){for($x=0;$x -lt $im.Width;$x++){$pixel=$im.GetPixel($x,$y);$bytes[$q]=$pixel.R;$bytes[$q+1]=$pixel.G;$bytes[$q+2]=$pixel.B;$bytes[$q+3]=[byte][math]::Round($pixel.A*128.0/255);$q+=4}}
   [IO.File]::WriteAllBytes($path,$bytes)
   if((Get-Item $path).Length -ne $bytes.Length){throw 'GS payload length mismatch'}
   [pscustomobject]@{File=[IO.Path]::GetFileName($path);Width=$im.Width;Height=$im.Height;Bytes=$bytes.Length;Layout='Linear RGBA, alpha 0-128; PSMCT32 upload candidate';DDS=[IO.Path]::GetFileName($target);ColorVerified=$false}
  }finally{$im.Dispose()}
 }
 $nativeRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V11_GS_Report.csv')
 Compress-Archive -Path (Join-Path $native '*') -DestinationPath (Join-Path $dest 'V11_GS_Linear.zip') -Force
 Compress-Archive -Path (Join-Path $dds '*') -DestinationPath (Join-Path $dest 'V11_DDS.zip') -Force
 $stage='V11 geometry cleanup'
 $unique=New-Object 'System.Collections.Generic.HashSet[string]';$kept=0;$duplicates=0
 $writer=New-Object IO.StreamWriter((Join-Path $dest 'c001_v11_candidate.obj'),$false,[Text.Encoding]::ASCII)
 try{foreach($line in [IO.File]::ReadLines($normalObj)){
  if($line.StartsWith('o ')){$unique.Clear()}
  if($line.StartsWith('f ')){$ids=@($line.Split(' ')[1..3] | Sort-Object);if(!$unique.Add(($ids -join '|'))){$duplicates++;continue};$kept++}
  $writer.WriteLine($line)
 }}finally{$writer.Dispose()}
 @("Vertices: $($verts.Count)","Faces retained: $kept","Duplicate faces removed within mesh: $duplicates","Original materials, skeleton, animation, color and UV accuracy unresolved","GS upload not tested on PS2") | Set-Content (Join-Path $dest 'V11_Status.txt')
 # V12: verify DDS payload round-trip and GS upload lengths; preserve unresolved semantics.
 $stage='V12 texture round-trip validation'
 $roundtrip=foreach($r in $tex){
  $stem=[IO.Path]::GetFileNameWithoutExtension($r.Preview)
  $path=Join-Path $dds ($stem+'.dds');$blob=[IO.File]::ReadAllBytes($path)
  $rawPath=Join-Path $rawTex ('{0:X6}_fmt{1}.bin' -f $r.Header,$r.Format)
  $original=[IO.File]::ReadAllBytes($rawPath)
  $payload=New-Object byte[] $r.Size;[Array]::Copy($blob,128,$payload,0,$r.Size)
  $sha=[Security.Cryptography.SHA256]::Create()
  try{$h1=[BitConverter]::ToString($sha.ComputeHash($original));$h2=[BitConverter]::ToString($sha.ComputeHash($payload))}finally{$sha.Dispose()}
  if($h1 -ne $h2){throw "DDS payload mismatch: $stem"}
  $gsPath=Join-Path $native ($stem+'.rgba32');$gs=[IO.File]::ReadAllBytes($gsPath)
  $im=New-Object Drawing.Bitmap((Join-Path $ps2 $r.Preview))
  try{if($gs.Length -ne $im.Width*$im.Height*4){throw "GS length mismatch: $stem"};$q=0
   for($y=0;$y -lt $im.Height;$y++){for($x=0;$x -lt $im.Width;$x++){$pixel=$im.GetPixel($x,$y);if($gs[$q] -ne $pixel.R -or $gs[$q+1] -ne $pixel.G -or $gs[$q+2] -ne $pixel.B -or $gs[$q+3] -ne [byte][math]::Round($pixel.A*128.0/255)){throw "GS pixel mismatch: $stem"};$q+=4}}
  }finally{$im.Dispose()}
  [pscustomobject]@{Texture=$stem;DDSMatchesSource=$true;GSMatchesResizedPNG=$true;SHA256=$h1;OriginalColorVerified=$false;HardwareVerified=$false}
 }
 $roundtrip | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V12_Texture_Roundtrip.csv')
 # Preserve skeleton and animation evidence with offsets, not guessed bone transforms.
 $stage='V12 skeleton evidence'
 $evidence=foreach($file in @($trb,(Join-Path $dest '2838_s1.white.win32.bin'))){
  $bytes=[IO.File]::ReadAllBytes($file);$ascii=[Text.Encoding]::ASCII.GetString($bytes)
  foreach($m in [regex]::Matches($ascii,'SEDB[A-Za-z0-9_]{3}|(?:[A-Za-z0-9_]{0,20})(?:bone|joint|skl|root|pelvis|spine|neck|head|hand|foot)[A-Za-z0-9_]{0,30}',[Text.RegularExpressions.RegexOptions]::IgnoreCase)){
   [pscustomobject]@{File=[IO.Path]::GetFileName($file);Offset=$m.Index;Token=$m.Value;Status='Evidence only; not a decoded bone'}
  }
 }
 $evidence | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V12_Skeleton_Evidence.csv')
 @('Extraction: three attempts per asset; no silent skip','DDS payload and GS pixel round-trip: checked','Original materials, skeleton transforms, animation, polygon reduction, native engine and ISO: pending','No cross-run resume; original game unchanged') | Set-Content (Join-Path $dest 'V12_Status.txt')
 # V13: topology-aware candidate reduction using spatial and UV clustering.
 $stage='V13 polygon reduction'
 $source=Join-Path $dest 'c001_v11_candidate.obj'
 $reduced=Join-Path $dest 'c001_v13_reduced.obj'
 $culture=[Globalization.CultureInfo]::InvariantCulture
 $positions=New-Object 'System.Collections.Generic.List[double[]]'
 $uvs=New-Object 'System.Collections.Generic.List[double[]]'
 $map=@{};$clusters=@{};$facesSeen=@{};$inputFaces=0;$outputFaces=0;$collapsed=0;$duplicate=0
 $writer=New-Object IO.StreamWriter($reduced,$false,[Text.Encoding]::ASCII)
 try {
  foreach($line in [IO.File]::ReadLines($source)){
   if($line.StartsWith('v ')){$p=$line.Split(' ');$positions.Add([double[]]@([double]::Parse($p[1],$culture),[double]::Parse($p[2],$culture),[double]::Parse($p[3],$culture)))}
   if($line.StartsWith('vt ')){$p=$line.Split(' ');$uvs.Add([double[]]@([double]::Parse($p[1],$culture),[double]::Parse($p[2],$culture)))}
   if($line.StartsWith('o ')){$map=@{};$clusters=@{};$facesSeen=@{}}
   if(!$line.StartsWith('f ')){$writer.WriteLine($line);continue}
   $inputFaces++;$parts=$line.Split(' ');$out=@()
   if($parts.Length -ne 4){throw 'Expected triangular OBJ face'}
   foreach($token in $parts[1..3]){
    if(!$map.ContainsKey($token)){
     $ids=$token.Split('/');$vi=[int]$ids[0]-1;$ti=[int]$ids[1]-1
     if($vi -lt 0 -or $vi -ge $positions.Count -or $ti -lt 0 -or $ti -ge $uvs.Count){throw 'OBJ index out of bounds'}
     $p=$positions[$vi];$uv=$uvs[$ti]
     $key=(@([math]::Floor($p[0]/0.008),[math]::Floor($p[1]/0.008),[math]::Floor($p[2]/0.008),[math]::Floor($uv[0]/0.025),[math]::Floor($uv[1]/0.025)) -join ',')
     if(!$clusters.ContainsKey($key)){$clusters[$key]=$token};$map[$token]=$clusters[$key]
    };$out+= $map[$token]
   }
   $ids=@($out | ForEach-Object {$_.Split('/')[0]})
   if(@($ids | Select-Object -Unique).Count -ne 3){$collapsed++;continue}
   $key=($ids | Sort-Object) -join ','
   if($facesSeen.ContainsKey($key)){$duplicate++;continue};$facesSeen[$key]=$true
   $writer.WriteLine('f '+($out -join ' '));$outputFaces++
  }
 }finally{$writer.Dispose()}
 if($outputFaces -le 0 -or $inputFaces -ne ($outputFaces+$collapsed+$duplicate)){throw 'Reduction accounting failed'}
 @("Input triangles: $inputFaces","Output triangles: $outputFaces","Collapsed triangles: $collapsed","Duplicate triangles: $duplicate","Position cell: 0.008; UV cell: 0.025","Original vertex arrays retained; visual quality and skinning not verified") | Set-Content (Join-Path $dest 'V13_Reduction.txt')


 # V14: compact independent OBJ index arrays, preserve face attributes and render reduced model.
 $stage='V14 compact geometry'
 $arrays=@{};$maps=@{};$compact=@{}
 foreach($kind in @('v','vt','vn')){$arrays[$kind]=New-Object 'System.Collections.Generic.List[string]';$maps[$kind]=@{};$compact[$kind]=New-Object 'System.Collections.Generic.List[string]'}
 $body=New-Object 'System.Collections.Generic.List[string]'
 $renderVerts=New-Object 'System.Collections.Generic.List[double[]]'
 $renderFaces=New-Object 'System.Collections.Generic.List[int[]]'
 foreach($line in [IO.File]::ReadLines($reduced)){
  $parts=$line.Split(' ');$kind=$parts[0]
  if($arrays.ContainsKey($kind)){$arrays[$kind].Add($line);continue}
  if($kind -ne 'f'){$body.Add($line);continue}
  if($parts.Length -ne 4){throw 'Non-triangular reduced face'}
  $tokens=@();$face=@()
  foreach($token in $parts[1..3]){
   $ids=$token.Split('/');if($ids.Length -ne 3){throw 'Missing OBJ attribute'}
   $newIds=@();$j=0
   foreach($k in @('v','vt','vn')){
    $id=[int]$ids[$j];$j++
    if($id -lt 1 -or $id -gt $arrays[$k].Count){throw "Invalid $k index $id"}
    if(!$maps[$k].ContainsKey($id)){
     $record=$arrays[$k][$id-1];$compact[$k].Add($record);$maps[$k][$id]=$compact[$k].Count
     if($k -eq 'v'){$xyz=$record.Split(' ');$renderVerts.Add([double[]]@([double]::Parse($xyz[1],$culture),[double]::Parse($xyz[2],$culture),[double]::Parse($xyz[3],$culture)))}
    }
    $newIds+=$maps[$k][$id]
   }
   $tokens+=($newIds -join '/');$face+=([int]$newIds[0]-1)
  }
  $renderFaces.Add([int[]]$face);$body.Add('f '+($tokens -join ' '))
 }
 if($renderFaces.Count -ne $outputFaces){throw 'Compaction changed triangle count'}
 $compactPath=Join-Path $dest 'c001_v14_compact.obj'
 $writer=New-Object IO.StreamWriter($compactPath,$false,[Text.Encoding]::ASCII)
 try{foreach($k in @('v','vt','vn')){foreach($record in $compact[$k]){$writer.WriteLine($record)}};foreach($record in $body){$writer.WriteLine($record)}}finally{$writer.Dispose()}
 [FFXPreview10]::Render($renderVerts.ToArray(),$renderFaces.ToArray(),(Join-Path $dest 'V14_Reduced_Front.png'),0)
 [FFXPreview10]::Render($renderVerts.ToArray(),$renderFaces.ToArray(),(Join-Path $dest 'V14_Reduced_ThreeQuarter.png'),0.65)
 $stats=foreach($k in @('v','vt','vn')){[pscustomobject]@{Attribute=$k;Before=$arrays[$k].Count;After=$compact[$k].Count;UnusedRemoved=($arrays[$k].Count-$compact[$k].Count)}}
 $stats | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V14_Compaction.csv')
 @("Triangles preserved: $($renderFaces.Count)",'Independent position, UV and normal indices remapped; neutral previews only','Original materials, skinning, animation, hardware and cross-run resume remain unresolved') | Set-Content (Join-Path $dest 'V14_Status.txt')
 # V15: recover original texture names from the RES directory and cross-check shader references.
 $stage='V15 material evidence'
 [byte[]]$materialBytes=[IO.File]::ReadAllBytes($trb)
 if($materialBytes.Length -lt 64){throw 'TRB resource header is truncated'}
 $entryCount=[BitConverter]::ToUInt32($materialBytes,48);$base=64+16*$entryCount
 if($entryCount -ne 47 -or $base -ge $materialBytes.Length){throw 'Unexpected RES directory layout'}
 $entries=@(for($i=0;$i -lt $entryCount;$i++){
  $q=64+16*$i;$id=[BitConverter]::ToUInt32($materialBytes,$q);$p=$base+[long][BitConverter]::ToUInt32($materialBytes,$q+4);$n=[BitConverter]::ToUInt32($materialBytes,$q+8)
  if($id -ne $i -or $p+$n -gt $materialBytes.Length){throw 'RES directory bounds or ID mismatch'}
  [pscustomobject]@{ID=$id;Offset=$p;Length=$n}
 })
 $names=$entries[46];$nameText=[Text.Encoding]::ASCII.GetString($materialBytes,[int]$names.Offset,[int]$names.Length)
 $paths=@([regex]::Matches($nameText,'c001[A-Za-z0-9_]+\.win32'))
 $named=Join-Path $dest 'V15_Named_Textures';New-Item -ItemType Directory -Path $named | Out-Null
 $lookup=@{}
 $nameRows=@(for($i=0;$i -lt 29;$i++){
  $name=[Text.Encoding]::ASCII.GetString($materialBytes,[int]($names.Offset+16*$i),16).Trim([char]0)
  if($name -notmatch '^c001[A-Za-z0-9_]+$' -or $paths.Count -lt 29 -or $paths[$i].Value -cne ($name+'.win32') -or $lookup.ContainsKey($name)){throw 'Texture name table mismatch'}
  $e=$entries[$i];$header=$e.Offset+64
  if([Text.Encoding]::ASCII.GetString($materialBytes,[int]$e.Offset,7) -ne 'SEDBtxb' -or [Text.Encoding]::ASCII.GetString($materialBytes,[int]$header,4) -ne 'GTEX'){throw 'Texture directory signature mismatch'}
  $r=@($tex | Where-Object {$_.Header -eq $header});if($r.Count -ne 1){throw 'Texture header association failed'}
  Copy-Item -LiteralPath (Join-Path $full $r[0].Preview) -Destination (Join-Path $named ($name+'.png'))
  $lookup[$name]=$true
  [pscustomobject]@{ID=$i;Name=$name;Header=$header;Width=$r[0].Width;Height=$r[0].Height;Evidence='RES directory and repeated name table; color interpretation unverified'}
 })
 $nameRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V15_Texture_Names.csv')
 $shaderRows=@(foreach($e in $entries[29..38]){
  if([Text.Encoding]::ASCII.GetString($materialBytes,[int]$e.Offset,7) -ne 'SEDBshd'){throw 'Shader signature mismatch'}
  $s=[Text.Encoding]::ASCII.GetString($materialBytes,[int]$e.Offset,[int]$e.Length)
  $groups=@([regex]::Matches($s,'c001_[A-Za-z0-9]+(?=_\d+\.vpo)') | ForEach-Object {$_.Value} | Select-Object -Unique)
  if($groups.Count -ne 1){throw 'Ambiguous shader group'}
  foreach($m in [regex]::Matches($s,'c001[A-Za-z0-9_]+\.dds')){
   $name=$m.Value.Substring(0,$m.Value.Length-4);if(!$lookup.ContainsKey($name)){throw "Unresolved shader texture $name"}
   [pscustomobject]@{ShaderID=$e.ID;MeshGroup=$groups[0];Texture=$name;ReferenceOffset=($e.Offset+$m.Index);Role='Unverified'}
  }
 })
 $shaderRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V15_Shader_References.csv')
 foreach($mesh in $meshRows){if(!($shaderRows | Where-Object {$_.MeshGroup -eq $mesh.Name})){throw "No shader reference for $($mesh.Name)"}}
 Compress-Archive -Path (Join-Path $named '*.png') -DestinationPath (Join-Path $dest 'V15_Named_Textures.zip') -Force
 @('29 texture names cross-checked against repeated resource names','10 shader groups linked by original names; texture roles and UV accuracy not verified','No guessed diffuse assignments applied; original neutral previews retained') | Set-Content (Join-Path $dest 'V15_Status.txt')


 # V16: candidate color materials, restricted to original shader references.
 $stage='V16 candidate materials'
 $colorMap=@{}
 foreach($group in ($shaderRows | Group-Object MeshGroup)){
  $choices=@($group.Group | Where-Object {$_.Texture -cmatch '^c001C_\d{2}$'} | Select-Object -ExpandProperty Texture -Unique)
  if($choices.Count -ne 1){throw "Ambiguous candidate color for $($group.Name)"}
  $colorMap[$group.Name]=$choices[0]
 }
 $materialFolder=Join-Path $dest 'V16_Textured_Candidate'
 New-Item -ItemType Directory -Path $materialFolder | Out-Null
 $materialRows=@(foreach($groupName in ($colorMap.Keys | Sort-Object)){
  $textureName=$colorMap[$groupName];$pngName=$textureName+'.png'
  Copy-Item -LiteralPath (Join-Path $named $pngName) -Destination (Join-Path $materialFolder $pngName) -Force
  [pscustomobject]@{MeshGroup=$groupName;ColorCandidate=$textureName;Evidence='Unique C_ texture in original shader references';Status='Candidate; shader semantics and UV orientation unverified'}
 })
 $materialRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V16_Material_Candidates.csv')
 $mtlLines=@('newmtl neutral','Kd 0.8 0.8 0.8','illum 1','')
 foreach($row in $materialRows){$mtlLines+=@(('newmtl '+$row.MeshGroup),'Kd 1 1 1','illum 1',('map_Kd '+$row.ColorCandidate+'.png'),'')}
 $mtlLines | Set-Content -Encoding ASCII (Join-Path $materialFolder 'candidate.mtl')
 $sourceObj=Join-Path $dest 'c001_clean_candidate.obj'
 $targetObj=Join-Path $materialFolder 'candidate.obj'
 $currentMaterial='neutral';$objectsSeen=0;$facesSeen=0
 $materialWriter=New-Object IO.StreamWriter($targetObj,$false,[Text.Encoding]::ASCII)
 try{
  foreach($objLine in [IO.File]::ReadLines($sourceObj)){
   if($objLine.StartsWith('mtllib ')){$materialWriter.WriteLine('mtllib candidate.mtl');continue}
   if($objLine -match '^o (c001_[A-Za-z0-9]+)_\d+$'){
    $currentMaterial=$Matches[1];if(!$colorMap.ContainsKey($currentMaterial)){throw "Missing candidate material $currentMaterial"};$objectsSeen++
    $materialWriter.WriteLine($objLine);$materialWriter.WriteLine('usemtl '+$currentMaterial);continue
   }
   if($objLine.StartsWith('usemtl ')){continue}
   if($objLine.StartsWith('f ')){if($currentMaterial -eq 'neutral'){throw 'Face before mesh material'};$facesSeen++}
   $materialWriter.WriteLine($objLine)
  }
 }finally{$materialWriter.Dispose()}
 if($objectsSeen -ne $meshRows.Count -or $facesSeen -le 0){throw 'Candidate OBJ coverage failed'}
 Compress-Archive -Path (Join-Path $materialFolder '*') -DestinationPath (Join-Path $dest 'V16_Textured_Candidate.zip') -Force
 @("Mesh objects: $objectsSeen","Faces: $facesSeen","Material groups: $($colorMap.Count)",'Candidate color maps only; transparency, shader behavior and UV orientation not verified. Open OBJ in a material-capable viewer. Neutral previews retained.') | Set-Content (Join-Path $dest 'V16_Status.txt')

 # V17: render both UV orientations without claiming either is original.
 $stage='V17 textured preview'
 Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
public static class FFXPreview17 {
 private struct Fragment { public double Depth; public Color RGB; public int Alpha; public Fragment(double d,Color c,int a){Depth=d;RGB=c;Alpha=a;} }
 public static void Render(double[][] v,double[][] uv,int[][] f,Bitmap[] tex,string path,double angle,bool flip,bool shaded=false,bool closeup=false,Bitmap mask=null,int maskMaterial=-1,int channel=0,bool invert=false,int cutoff=128,bool smooth=false,bool blend=false) {
  int N=closeup?1024:768; double[] z=new double[N*N]; for(int i=0;i<z.Length;i++)z[i]=double.NegativeInfinity;
  double[][] p=new double[v.Length][]; double c=Math.Cos(angle),s=Math.Sin(angle),loX=1e9,hiX=-1e9,loY=1e9,hiY=-1e9;
  for(int i=0;i<v.Length;i++){double x=c*v[i][0]+s*v[i][2],y=v[i][1],d=-s*v[i][0]+c*v[i][2];p[i]=new double[]{x,y,d};loX=Math.Min(loX,x);hiX=Math.Max(hiX,x);loY=Math.Min(loY,y);hiY=Math.Max(hiY,y);}
  double scale=(N-88)/Math.Max(1e-9,Math.Max(hiX-loX,hiY-loY)); if(closeup)scale*=3.2;
  foreach(double[] q in p){q[0]=N/2.0+(q[0]-(loX+hiX)/2)*scale;q[1]=N/2.0-(q[1]-(closeup?hiY-(hiY-loY)*.12:(loY+hiY)/2))*scale;}
  double[][] normals=new double[v.Length][]; for(int i=0;i<v.Length;i++)normals[i]=new double[3];
  if(smooth) { foreach(int[] t in f) { double[] a=p[t[0]],d=p[t[1]],e=p[t[2]]; double ux=d[0]-a[0],uy=d[1]-a[1],uz=(d[2]-a[2])*scale,vx=e[0]-a[0],vy=e[1]-a[1],vz=(e[2]-a[2])*scale; double nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx; for(int j=0;j<3;j++){double[] n=normals[t[j]];n[0]+=nx;n[1]+=ny;n[2]+=nz;} } foreach(double[] n in normals){double l=Math.Sqrt(n[0]*n[0]+n[1]*n[1]+n[2]*n[2]);if(l>1e-12){n[0]/=l;n[1]/=l;n[2]/=l;}} }
  using(Bitmap b=new Bitmap(N,N)){using(Graphics g=Graphics.FromImage(b))g.Clear(Color.FromArgb(235,239,244));
   var layers=blend?new System.Collections.Generic.List<Fragment>[N*N]:null; int fragmentCount=0;
   for(int pass=0;pass<(blend?2:1);pass++) foreach(int[] t in f){if(blend && ((t[6]==maskMaterial)!=(pass==1)))continue;Bitmap image=tex[t[6]];double[] a=p[t[0]],d=p[t[1]],e=p[t[2]];double ux=d[0]-a[0],uy=d[1]-a[1],vx=e[0]-a[0],vy=e[1]-a[1],det=ux*vy-uy*vx;if(Math.Abs(det)<1e-9)continue;
    double uz=(d[2]-a[2])*scale,vz=(e[2]-a[2])*scale,nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=det;double len=Math.Sqrt(nx*nx+ny*ny+nz*nz);double light=Math.Abs((nx*.3-ny*.4+nz*.866)/len);int shade=(int)(65+165*Math.Min(1,light));Color col=Color.FromArgb(shade,shade,Math.Min(255,shade+12));
    int x0=Math.Max(0,(int)Math.Floor(Math.Min(a[0],Math.Min(d[0],e[0])))),x1=Math.Min(N-1,(int)Math.Ceiling(Math.Max(a[0],Math.Max(d[0],e[0]))));int y0=Math.Max(0,(int)Math.Floor(Math.Min(a[1],Math.Min(d[1],e[1])))),y1=Math.Min(N-1,(int)Math.Ceiling(Math.Max(a[1],Math.Max(d[1],e[1]))));
    for(int y=y0;y<=y1;y++)for(int x=x0;x<=x1;x++){double dx=x+.5-a[0],dy=y+.5-a[1],u=(dx*vy-dy*vx)/det,w=(ux*dy-uy*dx)/det;if(u<0||w<0||u+w>1)continue;double depth=a[2]+u*(d[2]-a[2])+w*(e[2]-a[2]);int k=y*N+x;if(depth>z[k]){double tu=uv[t[3]][0]*(1-u-w)+uv[t[4]][0]*u+uv[t[5]][0]*w;double tv=uv[t[3]][1]*(1-u-w)+uv[t[4]][1]*u+uv[t[5]][1]*w;tu-=Math.Floor(tu);tv-=Math.Floor(tv);if(flip)tv=1-tv;Color sample=image.GetPixel(Math.Min(image.Width-1,(int)(tu*image.Width)),Math.Min(image.Height-1,(int)(tv*image.Height)));int opacity=255;if(mask!=null && t[6]==maskMaterial){Color m=mask.GetPixel(Math.Min(mask.Width-1,(int)(tu*mask.Width)),Math.Min(mask.Height-1,(int)(tv*mask.Height)));opacity=channel==0?m.R:m.B;if(invert)opacity=255-opacity;if(opacity<(blend?1:cutoff))continue;}if(!blend || pass==0)z[k]=depth;double pixelLight=light;if(smooth){double[] na=normals[t[0]],nb=normals[t[1]],nc=normals[t[2]];double q=1-u-w;double lx=q*na[0]+u*nb[0]+w*nc[0],ly=q*na[1]+u*nb[1]+w*nc[1],lz=q*na[2]+u*nb[2]+w*nc[2];double ll=Math.Sqrt(lx*lx+ly*ly+lz*lz);if(ll>1e-12)pixelLight=Math.Abs((lx*.3-ly*.4+lz*.866)/ll);}double factor=shaded?(.45+.55*Math.Min(1,pixelLight)):1; Color rgb=Color.FromArgb((int)(sample.R*factor),(int)(sample.G*factor),(int)(sample.B*factor));if(blend && pass==1){if(++fragmentCount>2000000)throw new InvalidOperationException("Hair fragment safety budget exceeded");if(layers[k]==null)layers[k]=new System.Collections.Generic.List<Fragment>();layers[k].Add(new Fragment(depth,rgb,opacity));}else b.SetPixel(x,y,rgb);}}
   }
   if(blend)for(int k=0;k<layers.Length;k++){var list=layers[k];if(list==null)continue;list.Sort((a,d)=>a.Depth.CompareTo(d.Depth));Color bg=b.GetPixel(k%N,k/N);double r=bg.R,g=bg.G,bl=bg.B;foreach(Fragment frag in list){double alpha=frag.Alpha/255.0;r=frag.RGB.R*alpha+r*(1-alpha);g=frag.RGB.G*alpha+g*(1-alpha);bl=frag.RGB.B*alpha+bl*(1-alpha);}b.SetPixel(k%N,k/N,Color.FromArgb((int)Math.Round(r),(int)Math.Round(g),(int)Math.Round(bl)));}
   b.Save(path,System.Drawing.Imaging.ImageFormat.Png);
  }
 }
}
'@
 $pv=New-Object 'System.Collections.Generic.List[double[]]'
 $pt=New-Object 'System.Collections.Generic.List[double[]]'
 $pf=New-Object 'System.Collections.Generic.List[int[]]'
 $pb=New-Object 'System.Collections.Generic.List[System.Drawing.Bitmap]'
 $pm=@{};$active=-1;$culture=[Globalization.CultureInfo]::InvariantCulture
 try {
  foreach($row in $materialRows){$pm[$row.MeshGroup]=$pb.Count;$pb.Add([System.Drawing.Bitmap]::new((Join-Path $materialFolder ($row.ColorCandidate+'.png'))))}
  foreach($ln in [IO.File]::ReadLines($targetObj)){
   $tok=$ln.Split(' ')
   switch($tok[0]){
    'v' {$pv.Add([double[]]@([double]::Parse($tok[1],$culture),[double]::Parse($tok[2],$culture),[double]::Parse($tok[3],$culture)))}
    'vt' {$pt.Add([double[]]@([double]::Parse($tok[1],$culture),[double]::Parse($tok[2],$culture)))}
    'usemtl' {if(!$pm.ContainsKey($tok[1])){throw 'Unknown preview material'};$active=$pm[$tok[1]]}
    'f' {if($active -lt 0 -or $tok.Count -ne 4){throw 'Invalid preview face'};$a=$tok[1].Split('/');$b=$tok[2].Split('/');$c=$tok[3].Split('/');$pf.Add([int[]]@(([int]$a[0]-1),([int]$b[0]-1),([int]$c[0]-1),([int]$a[1]-1),([int]$b[1]-1),([int]$c[1]-1),$active))}
   }
  }
  foreach($face in $pf){for($j=0;$j -lt 3;$j++){if($face[$j] -lt 0 -or $face[$j] -ge $pv.Count -or $face[$j+3] -lt 0 -or $face[$j+3] -ge $pt.Count){throw 'Preview index out of bounds'}}}
  if($pf.Count -ne $facesSeen){throw 'Preview face count mismatch'}
  foreach($view in @(@('Front',0),@('ThreeQuarter',0.65),@('Side',1.570796),@('Rear',3.141593))){
   foreach($flip in @($false,$true)){
    $suffix=if($flip){'FlipV'}else{'DirectV'}
    [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest ('V17_'+$view[0]+'_'+$suffix+'.png')),[double]$view[1],$flip,$false,$false)
   }
  }
  $stage='V18 shaded previews and alpha evidence'
  foreach($view in @(@('Front',0),@('ThreeQuarter',0.65),@('Rear',3.141593))){
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest ('V18_Shaded_'+$view[0]+'.png')),[double]$view[1],$false,$true,$false)
  }
  [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V18_Head.png'),0.65,$false,$true,$true)
  $alphaRows=@(foreach($textureFile in (Get-ChildItem -LiteralPath $named -Filter '*.png' -File)){
   $alphaBitmap=[System.Drawing.Bitmap]::new($textureFile.FullName)
   try {
    $minA=255;$maxA=0;$nonOpaque=0
    for($ay=0;$ay -lt $alphaBitmap.Height;$ay++){for($ax=0;$ax -lt $alphaBitmap.Width;$ax++){
     $av=[int]$alphaBitmap.GetPixel($ax,$ay).A
     if($av -lt $minA){$minA=$av};if($av -gt $maxA){$maxA=$av};if($av -lt 255){$nonOpaque++}
    }}
    [pscustomobject]@{Texture=$textureFile.BaseName;Width=$alphaBitmap.Width;Height=$alphaBitmap.Height;MinAlpha=$minA;MaxAlpha=$maxA;NonOpaquePixels=$nonOpaque;Role='Unverified'}
   }finally{$alphaBitmap.Dispose()}
  })
  if($alphaRows.Count -ne 29){throw 'V18 alpha audit texture count mismatch'}
  $alphaRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V18_Alpha_Audit.csv')
  @('Direct UV candidate; illustrative face-normal lighting, not original shader. Head crop uses upper 12 percent of model height. Alpha audited, not applied; separate mask semantics unresolved.') | Set-Content (Join-Path $dest 'V18_Status.txt')

  $stage='V19 hair mask comparison'
  if(!$pm.ContainsKey('c001_4hair')){throw 'Hair material missing'}
  $maskPath=Join-Path $named 'c001TP_04.png'
  $hairMask=[System.Drawing.Bitmap]::new($maskPath)
  try {
   $maskRows=@(foreach($channel in @(0,1)){
    $channelName=if($channel -eq 0){'Red'}else{'Blue'}
    $below=0;$above=0
    for($my=0;$my -lt $hairMask.Height;$my++){for($mx=0;$mx -lt $hairMask.Width;$mx++){
     $pixel=$hairMask.GetPixel($mx,$my);$value=if($channel -eq 0){$pixel.R}else{$pixel.B}
     if($value -lt 128){$below++}else{$above++}
    }}
    foreach($invertMask in @($false,$true)){
     $polarity=if($invertMask){'Inverse'}else{'Direct'}
     $previewName='V19_Hair_'+$channelName+'_'+$polarity+'.png'
     [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest $previewName),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],[int]$channel,[bool]$invertMask)
    }
    [pscustomobject]@{Channel=$channelName;Below128=$below;AtLeast128=$above;Status='Candidate only'}
   })
   $stage='V20 threshold and smooth shading comparison'
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Red_64.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],0,$false,64,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Red_96.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],0,$false,96,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Red_160.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],0,$false,160,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Red_192.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],0,$false,192,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Blue_64.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],1,$false,64,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Blue_96.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],1,$false,96,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Blue_160.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],1,$false,160,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Blue_192.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],1,$false,192,$false)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Smooth_Head.png'),0.65,$false,$true,$true,$null,-1,0,$false,128,$true)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V20_Smooth_Body.png'),0.65,$false,$true,$false,$null,-1,0,$false,128,$true)
   'Threshold candidates only; smooth shading uses area-weighted vertex normals; no alpha blending or original shader reconstruction.' | Set-Content (Join-Path $dest 'V20_Status.txt')
   $stage='V21 depth sorted hair blending'
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V21_Blend_Red_Head.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],0,$false,0,$true,$true)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V21_Blend_Red_Front.png'),0,$false,$true,$false,$hairMask,[int]$pm['c001_4hair'],0,$false,0,$true,$true)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V21_Blend_Blue_Head.png'),0.65,$false,$true,$true,$hairMask,[int]$pm['c001_4hair'],1,$false,0,$true,$true)
   [FFXPreview17]::Render($pv.ToArray(),$pt.ToArray(),$pf.ToArray(),$pb.ToArray(),(Join-Path $dest 'V21_Blend_Blue_Front.png'),0,$false,$true,$false,$hairMask,[int]$pm['c001_4hair'],1,$false,0,$true,$true)
   'Candidate alpha compositing: opaque depth pass, hair fragments sorted far to near per pixel; direct red and blue mask channels. Original shader semantics unverified.' | Set-Content (Join-Path $dest 'V21_Status.txt')
   $maskRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V19_Mask_Report.csv')
  }finally{$hairMask.Dispose()}
  @('Hair-only mask candidates from original shader reference c001TP_04. Red and blue channels, both polarities, cutoff 128. No original shader semantics claimed. V18 opaque head retained as control. Other materials unchanged.') | Set-Content (Join-Path $dest 'V19_Status.txt')
 } finally {foreach($bitmap in $pb){$bitmap.Dispose()}}
 @('Opaque unlit candidate color previews; both V orientations shown. Alpha and shader behavior not reconstructed.',"Faces: $($pf.Count)","Vertices: $($pv.Count)") | Set-Content (Join-Path $dest 'V17_Status.txt')


 $stage='V22 normal map candidate analysis'
 $normalRefs=@(Import-Csv -LiteralPath (Join-Path $dest 'V15_Shader_References.csv') | Where-Object {$_.Texture -match '^c001N_[0-9]+$'})
 if($normalRefs.Count -ne 7){throw 'Unexpected normal texture reference count'}
 $normalNames=@($normalRefs | Select-Object -ExpandProperty Texture -Unique)
 $normalRows=@(foreach($normalName in $normalNames){
  $normalImage=[System.Drawing.Bitmap]::new((Join-Path $named ($normalName+'.png')))
  try {
   $sampleCount=0;$outside=0;$sumZ=0.0;$sumError=0.0
   $step=[math]::Max(1,[int][math]::Floor([math]::Sqrt($normalImage.Width*$normalImage.Height/65536.0)))
   for($ny=0;$ny -lt $normalImage.Height;$ny+=$step){for($nx=0;$nx -lt $normalImage.Width;$nx+=$step){
    $np=$normalImage.GetPixel($nx,$ny);$vx=$np.R/127.5-1;$vy=$np.G/127.5-1;$vz=$np.B/127.5-1
    $radius=$vx*$vx+$vy*$vy;if($radius -gt 1){$outside++}
    $sumZ+=[math]::Sqrt([math]::Max(0,1-$radius));$sumError+=[math]::Abs([math]::Sqrt($radius+$vz*$vz)-1);$sampleCount++
   }}
   [pscustomobject]@{Texture=$normalName;Width=$normalImage.Width;Height=$normalImage.Height;Samples=$sampleCount;XYOutsideUnitDisk=$outside;MeanReconstructedZ=$sumZ/$sampleCount;MeanRGBLengthError=$sumError/$sampleCount;Status='Candidate encoding only'}
  }finally{$normalImage.Dispose()}
 })
 $normalRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V22_Normal_Audit.csv')
 $normalRefs | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V22_Normal_References.csv')
 $stage='V22 skeleton resource preservation'
 [byte[]]$skSource=[IO.File]::ReadAllBytes($trb)
 $skText=[Text.Encoding]::ASCII.GetString($skSource)
 $skMatches=@([regex]::Matches($skText,'SEDBSKL'))
 if($skMatches.Count -ne 1){throw 'Expected exactly one skeleton signature'}
 $skOffset=$skMatches[0].Index
 $skEntry=@($entries | Where-Object {$_.Offset -eq $skOffset})
 if($skEntry.Count -ne 1){throw 'Skeleton signature does not match resource directory'}
 $skLength=[int]$skEntry[0].Length
 if($skLength -le 0 -or $skOffset+$skLength -gt $skSource.Length){throw 'Skeleton bounds invalid'}
 $skRaw=New-Object byte[] $skLength
 [Array]::Copy($skSource,$skOffset,$skRaw,0,$skLength)
 $skPath=Join-Path $dest 'V22_Skeleton_Raw.bin'
 [IO.File]::WriteAllBytes($skPath,$skRaw)
 [pscustomobject]@{Offset=$skOffset;Length=$skLength;SHA256=(Get-FileHash -LiteralPath $skPath -Algorithm SHA256).Hash;Status='Raw resource only; hierarchy and weights unresolved'} | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V22_Skeleton_Report.csv')
 'Normal map references and candidate channel statistics only; original tangent basis and shader semantics unresolved. Skeleton raw resource preserved, not decoded.' | Set-Content (Join-Path $dest 'V22_Status.txt')


 $stage='V23 skeleton hierarchy decoding'
 # Layout verified against the supplied c001 skeleton; reject other layouts.
 if($skRaw.Length -ne 46392 -or [BitConverter]::ToInt32($skRaw,52) -ne 44176){throw 'Unsupported skeleton layout'}
 $skNames=[Text.Encoding]::ASCII.GetString($skRaw,44256,$skRaw.Length-44256).Split([char]0)
 $bones=@(for($bi=0;$bi -lt 251;$bi++){
  $bo=80+176*$bi
  $ni=[BitConverter]::ToInt32($skRaw,$bo);$ti=[BitConverter]::ToInt32($skRaw,$bo+4)
  $parent=[BitConverter]::ToInt32($skRaw,$bo+56);$child=[BitConverter]::ToInt32($skRaw,$bo+60);$sibling=[BitConverter]::ToInt32($skRaw,$bo+64)
  if($ni -lt 0 -or $ni -ge $skNames.Length -or $ti -lt 0 -or $ti -ge $skNames.Length){throw "Invalid name index at bone $bi"}
  if(!$skNames[$ni] -or $skNames[$ti] -notin @('JointNode','NullNode')){throw "Invalid node name/type at $bi"}
  if([BitConverter]::ToInt32($skRaw,$bo+68) -ne $bi -or $parent -lt -1 -or $parent -ge $bi -or ($bi -gt 0 -and $parent -lt 0)){throw "Invalid hierarchy at $bi"}
  $trs=@(for($k=0;$k -lt 10;$k++){[BitConverter]::ToSingle($skRaw,$bo+16+4*$k)})
  foreach($v in $trs){if([single]::IsNaN($v) -or [single]::IsInfinity($v)){throw "Nonfinite transform at $bi"}}
  $ql=0.0;for($k=3;$k -le 6;$k++){$ql+=$trs[$k]*$trs[$k]};if([math]::Abs($ql-1) -gt 0.001){throw "Invalid quaternion at $bi"}
  [pscustomobject]@{Id=$bi;Name=$skNames[$ni];Type=$skNames[$ti];Parent=$parent;FirstChild=$child;NextSibling=$sibling;TX=$trs[0];TY=$trs[1];TZ=$trs[2];QX=$trs[3];QY=$trs[4];QZ=$trs[5];QW=$trs[6];SX=$trs[7];SY=$trs[8];SZ=$trs[9]}
 })
 foreach($bone in $bones){
  $seen=@{};$ci=$bone.FirstChild
  while($ci -ne -1){if($ci -lt 0 -or $ci -ge $bones.Count -or $seen.ContainsKey($ci) -or $bones[$ci].Parent -ne $bone.Id){throw "Invalid child chain at $($bone.Id)"};$seen[$ci]=$true;$ci=$bones[$ci].NextSibling}
  $expected=@($bones | Where-Object {$_.Parent -eq $bone.Id}).Count
  if($seen.Count -ne $expected){throw "Incomplete child chain at $($bone.Id)"}
 }
 $bones | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V23_Bones.csv')
 $bones | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $dest 'V23_Bones.json')
 '251 nodes; names, parent and child chains validated; local TRS candidate fields exported. Bind matrices, coordinate conventions, skin weights and animation remain unresolved.' | Set-Content (Join-Path $dest 'V23_Status.txt')

 $stage='V24 candidate global transforms and inverse matrices'
 # Dependency-free double precision matrix operations for Windows PowerShell.
 function Multiply24([double[]]$a,[double[]]$b){
  $out=New-Object double[] 16
  for($r=0;$r -lt 4;$r++){for($c=0;$c -lt 4;$c++){for($k=0;$k -lt 4;$k++){$out[4*$r+$c]+=$a[4*$r+$k]*$b[4*$k+$c]}}}
  return ,$out
 }
 function Invert24([double[]]$a){
  $m=New-Object double[] 32
  for($r=0;$r -lt 4;$r++){for($c=0;$c -lt 4;$c++){$m[8*$r+$c]=$a[4*$r+$c]};$m[8*$r+4+$r]=1}
  for($c=0;$c -lt 4;$c++){
   $pivot=$c
   for($r=$c+1;$r -lt 4;$r++){if([math]::Abs($m[8*$r+$c]) -gt [math]::Abs($m[8*$pivot+$c])){$pivot=$r}}
   if([math]::Abs($m[8*$pivot+$c]) -lt 1e-14){throw 'Singular candidate matrix'}
   for($k=0;$k -lt 8;$k++){$tmp=$m[8*$c+$k];$m[8*$c+$k]=$m[8*$pivot+$k];$m[8*$pivot+$k]=$tmp}
   $div=$m[8*$c+$c];for($k=0;$k -lt 8;$k++){$m[8*$c+$k]/=$div}
   for($r=0;$r -lt 4;$r++){if($r -ne $c){$factor=$m[8*$r+$c];for($k=0;$k -lt 8;$k++){$m[8*$r+$k]-=$factor*$m[8*$c+$k]}}}
  }
  $out=New-Object double[] 16
  for($r=0;$r -lt 4;$r++){for($c=0;$c -lt 4;$c++){$out[4*$r+$c]=$m[8*$r+4+$c]}}
  return ,$out
 }
 $world=New-Object 'System.Collections.Generic.List[object]'
 $matrixRows=@(foreach($bone in $bones){
  $x=[double]$bone.QX;$y=[double]$bone.QY;$z=[double]$bone.QZ;$w=[double]$bone.QW
  $n=[math]::Sqrt($x*$x+$y*$y+$z*$z+$w*$w)
  if($n -lt 1e-12 -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){throw "Invalid quaternion at $($bone.Id)"}
  $x/=$n;$y/=$n;$z/=$n;$w/=$n
  $local=[double[]]@(
   ($bone.SX*(1-2*($y*$y+$z*$z))),($bone.SX*2*($x*$y+$z*$w)),($bone.SX*2*($x*$z-$y*$w)),0,
   ($bone.SY*2*($x*$y-$z*$w)),($bone.SY*(1-2*($x*$x+$z*$z))),($bone.SY*2*($y*$z+$x*$w)),0,
   ($bone.SZ*2*($x*$z+$y*$w)),($bone.SZ*2*($y*$z-$x*$w)),($bone.SZ*(1-2*($x*$x+$y*$y))),0,
   $bone.TX,$bone.TY,$bone.TZ,1
  )
  $g=$local
  if($bone.Parent -ge 0){$g=Multiply24 $local ($world[$bone.Parent])}
  $world.Add($g)
  $inv=Invert24 $g
  $check=Multiply24 $g $inv;$err=0.0
  $row=[ordered]@{Id=$bone.Id;Name=$bone.Name;Parent=$bone.Parent;X=$g[12];Y=$g[13];Z=$g[14]}
  for($r=1;$r -le 4;$r++){for($c=1;$c -le 4;$c++){
   $key="M$r$c";$target=0;if($r -eq $c){$target=1}
   $idx=4*($r-1)+$c-1;$err=[math]::Max($err,[math]::Abs($check[$idx]-$target));$row["Global_$key"]=$g[$idx];$row["Inverse_$key"]=$inv[$idx]
  }}
  if([double]::IsNaN($err) -or $err -gt 0.0001){throw "Matrix roundtrip failed at $($bone.Id)"}
  $row['RoundtripError']=$err;[pscustomobject]$row
 })
 $matrixRows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V24_Matrices.csv')
 $stage='V24 skeleton and geometry overlay'
 $culture=[Globalization.CultureInfo]::InvariantCulture
 $points=@(foreach($line in [IO.File]::ReadLines((Join-Path $dest 'c001_clean_candidate.obj'))){if($line.StartsWith('v ')){$p=$line.Split(' ',[StringSplitOptions]::RemoveEmptyEntries);[pscustomobject]@{X=[double]::Parse($p[1],$culture);Y=[double]::Parse($p[2],$culture);Z=[double]::Parse($p[3],$culture)}}})
 if(!$points.Count){throw 'No mesh vertices for overlay'}
 function Project24($p,[double]$angle){return [pscustomobject]@{U=($p.X*[math]::Cos($angle)+$p.Z*[math]::Sin($angle));V=$p.Y}}
 foreach($view in @(@{Name='Front';Angle=0.0},@{Name='Side';Angle=1.57079632679},@{Name='ThreeQuarter';Angle=0.65})){
  $mesh2=@(foreach($p in $points){Project24 $p $view.Angle});$bone2=@(foreach($p in $matrixRows){Project24 $p $view.Angle})
  $all=$mesh2+$bone2;$minU=($all|Measure-Object U -Minimum).Minimum;$maxU=($all|Measure-Object U -Maximum).Maximum;$minV=($all|Measure-Object V -Minimum).Minimum;$maxV=($all|Measure-Object V -Maximum).Maximum
  $scale=700/[math]::Max(0.00001,[math]::Max($maxU-$minU,$maxV-$minV));$midU=($minU+$maxU)/2;$midV=($minV+$maxV)/2
  $bmp=[System.Drawing.Bitmap]::new(800,800);$gfx=[System.Drawing.Graphics]::FromImage($bmp);$pen=[System.Drawing.Pen]::new([System.Drawing.Color]::Orange,1.5)
  try{
   $gfx.Clear([System.Drawing.Color]::FromArgb(20,25,35));$gfx.SmoothingMode=[System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
   foreach($p in $mesh2){$gfx.FillRectangle([System.Drawing.Brushes]::SlateGray,[single](400+($p.U-$midU)*$scale),[single](400-($p.V-$midV)*$scale),[single]1,[single]1)}
   for($i=0;$i -lt $bone2.Count;$i++){$p=$bone2[$i];$x=[single](400+($p.U-$midU)*$scale);$y=[single](400-($p.V-$midV)*$scale);$parent=$bones[$i].Parent;if($parent -ge 0){$a=$bone2[$parent];$gfx.DrawLine($pen,$x,$y,[single](400+($a.U-$midU)*$scale),[single](400-($a.V-$midV)*$scale))};$gfx.FillEllipse([System.Drawing.Brushes]::Cyan,[single]($x-2),[single]($y-2),[single]4,[single]4)}
   $gfx.DrawString('Candidate skeleton / original mesh coordinates (no fitting)',[System.Drawing.SystemFonts]::DefaultFont,[System.Drawing.Brushes]::White,10,10)
   $bmp.Save((Join-Path $dest ('V24_'+$view.Name+'.png')),[System.Drawing.Imaging.ImageFormat]::Png)
  }finally{$pen.Dispose();$gfx.Dispose();$bmp.Dispose()}
 }
 'Candidate row-vector S*R*T, local*parent; inverse matrices are mathematical inverses, not verified original bind matrices. Overlay uses unchanged mesh coordinates. Skin weights and animation unresolved.' | Set-Content (Join-Path $dest 'V24_Status.txt')


 $stage='V25 coordinate and skin evidence'
 # Preserve original matrices; use a separate uniform bounds-fit for visualization only.
 $lo25=($points|Measure-Object Y -Minimum).Minimum;$hi25=($points|Measure-Object Y -Maximum).Maximum
 $blo25=($matrixRows|Measure-Object Y -Minimum).Minimum;$bhi25=($matrixRows|Measure-Object Y -Maximum).Maximum
 if($bhi25-$blo25 -lt 1e-8){throw 'Invalid skeleton height'}
 $factor25=($hi25-$lo25)/($bhi25-$blo25);$shift25=$lo25-$factor25*$blo25
 $aligned25=@(foreach($b25 in $matrixRows){[pscustomobject]@{Id=$b25.Id;Name=$b25.Name;Parent=$b25.Parent;X=$b25.X*$factor25;Y=$b25.Y*$factor25+$shift25;Z=$b25.Z*$factor25}})
 $aligned25 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V25_Aligned_Bones.csv')
 @("Mesh Y: $lo25 to $hi25","Skeleton Y: $blo25 to $bhi25","Uniform scale: $factor25","Y translation: $shift25",'Bounds fit only; original position quantization and bind pose not verified. Original matrices preserved.') | Set-Content (Join-Path $dest 'V25_Alignment.txt')
 foreach($view in @(@{Name='Front';Angle=0.0},@{Name='Side';Angle=1.57079632679},@{Name='ThreeQuarter';Angle=0.65})){
  $mesh2=@(foreach($p in $points){Project24 $p $view.Angle});$bone2=@(foreach($p in $aligned25){Project24 $p $view.Angle})
  $all=$mesh2+$bone2;$minU=($all|Measure-Object U -Minimum).Minimum;$maxU=($all|Measure-Object U -Maximum).Maximum;$minV=($all|Measure-Object V -Minimum).Minimum;$maxV=($all|Measure-Object V -Maximum).Maximum
  $scale=700/[math]::Max(0.00001,[math]::Max($maxU-$minU,$maxV-$minV));$midU=($minU+$maxU)/2;$midV=($minV+$maxV)/2
  $bmp=[System.Drawing.Bitmap]::new(800,800);$gfx=[System.Drawing.Graphics]::FromImage($bmp);$pen=[System.Drawing.Pen]::new([System.Drawing.Color]::Orange,1.5)
  try{
   $gfx.Clear([System.Drawing.Color]::FromArgb(20,25,35));$gfx.SmoothingMode=[System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
   foreach($p in $mesh2){$gfx.FillRectangle([System.Drawing.Brushes]::SlateGray,[single](400+($p.U-$midU)*$scale),[single](400-($p.V-$midV)*$scale),[single]1,[single]1)}
   for($i=0;$i -lt $bone2.Count;$i++){$p=$bone2[$i];$x=[single](400+($p.U-$midU)*$scale);$y=[single](400-($p.V-$midV)*$scale);$parent=$bones[$i].Parent;if($parent -ge 0){$a=$bone2[$parent];$gfx.DrawLine($pen,$x,$y,[single](400+($a.U-$midU)*$scale),[single](400-($a.V-$midV)*$scale))};$gfx.FillEllipse([System.Drawing.Brushes]::Cyan,[single]($x-2),[single]($y-2),[single]4,[single]4)}
   $gfx.DrawString('Candidate bounds alignment / not verified bind pose',[System.Drawing.SystemFonts]::DefaultFont,[System.Drawing.Brushes]::White,10,10)
   $bmp.Save((Join-Path $dest ('V25_Aligned_'+$view.Name+'.png')),[System.Drawing.Imaging.ImageFormat]::Png)
  }finally{$pen.Dispose();$gfx.Dispose();$bmp.Dispose()}
 }

 $stage='V25 skin candidate extraction'
 $skinRows25=@();$total25=0
 $sw25=New-Object IO.StreamWriter((Join-Path $dest 'V25_Skin_Candidates.csv'),$false,[Text.Encoding]::ASCII)
 try{
  $sw25.WriteLine('MeshOffset,Vertex,I0,I1,I2,I3,W0,W1,W2,W3')
  foreach($st25 in @($streamRows|Where-Object {$_.BoundsValid -and $_.Stride -ge 28})){
   $buf25=[IO.File]::ReadAllBytes((Join-Path $geo $st25.File));$bad25=0;$max25=0
   if($buf25.Length -ne $st25.Count*$st25.Stride){throw 'Skin stream length mismatch'}
   for($j25=0;$j25 -lt $st25.Count;$j25++){
    $off25=$j25*$st25.Stride;$sum25=0;$values25=@()
    for($k25=0;$k25 -lt 4;$k25++){$values25+=[int]$buf25[$off25+12+$k25]}
    for($k25=0;$k25 -lt 4;$k25++){$w25=[int]$buf25[$off25+16+$k25];$sum25+=$w25;$values25+=$w25;if($w25 -gt 0){$max25=[math]::Max($max25,$values25[$k25]);if($values25[$k25] -eq 255){$bad25++}}}
    if($sum25 -ne 255){$bad25++}
    $sw25.WriteLine(([string]$st25.MeshOffset+','+$j25+','+($values25 -join ',')))
   }
   if($bad25 -ne 0){throw "Skin candidate invariant failed at $($st25.MeshOffset)"}
   $total25+=$st25.Count;$skinRows25+=[pscustomobject]@{Mesh=$st25.Name;MeshOffset=$st25.MeshOffset;Vertices=$st25.Count;IndexOffset=12;WeightOffset=16;MaxActiveIndex=$max25;Invalid=$bad25;Status='Local palette candidate; mapping unresolved'}
  }
 }finally{$sw25.Dispose()}
 if($total25 -ne $points.Count){throw 'Skin candidate vertex count mismatch'}
 $skinRows25 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V25_Skin_Audit.csv')
 @("Vertices: $total25",'Four weight bytes sum to 255; active index bytes are not 255. Local palette mapping and original bind matrices unresolved. No skin deformation claimed.') | Set-Content (Join-Path $dest 'V25_Status.txt')

 $stage='V26 palette evidence and bind identity audit'
 $palette26=New-Object 'System.Collections.Generic.List[object]'
 $chunks26=New-Object 'System.Collections.Generic.List[object]'
 $usage26=@{}
 foreach($row26 in Import-Csv (Join-Path $dest 'V25_Skin_Candidates.csv')){
  $key26=[string]$row26.MeshOffset
  if(!$usage26.ContainsKey($key26)){$usage26[$key26]=@{}}
  for($k26=0;$k26 -lt 4;$k26++){
   $weight26=[int]$row26.("W"+$k26)
   if($weight26 -gt 0){$idx26=[int]$row26.("I"+$k26);$usage26[$key26][$idx26]=1}
  }
 }
 foreach($part26 in Get-ChildItem -LiteralPath $geo -File -Filter '*_wrb.bin'){
  $raw26=[IO.File]::ReadAllBytes($part26.FullName)
  foreach($mesh26 in $meshRows){
   $key26=[string]$mesh26.Offset
   if(!$usage26.ContainsKey($key26)){throw "Missing skin evidence for mesh $key26"}
   $max26=[int](($usage26[$key26].Keys | Measure-Object -Maximum).Maximum)
   $q26=[int]$mesh26.Offset+32;$end26=[int]($mesh26.Offset+$mesh26.Span)
   if($end26 -gt $raw26.Length){continue}
   while($q26+16 -le $end26){
    $tag26=[Text.Encoding]::ASCII.GetString($raw26,$q26,4).Trim([char]0)
    $n26=BE32 $raw26 ($q26+8);$pad26=BE32 $raw26 ($q26+12)
    if($n26 -lt 16 -or $pad26 -lt $n26 -or $q26+$pad26 -gt $end26){break}
    $chunks26.Add([pscustomobject]@{MeshOffset=$key26;Tag=$tag26;Offset=$q26;Size=$n26;MaxActiveIndex=$max26})
    if($tag26 -notin @('STR','STMS') -and $n26 -le 4096){
     foreach($width26 in @(1,2,4)){
      foreach($skip26 in @(0,4,8,12,16)){
       $start26=$q26+16+$skip26;$remain26=$q26+$n26-$start26
       if($remain26 -le 0 -or $remain26%$width26){continue}
       $count26=[int]($remain26/$width26)
       if($count26 -le $max26 -or $count26 -gt $bones.Count){continue}
       $ids26=@(for($j26=0;$j26 -lt $count26;$j26++){
        $at26=$start26+$j26*$width26
        switch($width26){1{[int]$raw26[$at26]} 2{BE16 $raw26 $at26} 4{BE32 $raw26 $at26}}
       })
       if(@($ids26 | Where-Object {$_ -ge $bones.Count}).Count -ne 0){continue}
       if(@($ids26 | Sort-Object -Unique).Count -ne $ids26.Count){continue}
       $palette26.Add([pscustomobject]@{MeshOffset=$key26;Tag=$tag26;Offset=$start26;Width=$width26;Count=$count26;BoneIds=($ids26 -join ';');Status='Structural candidate only'})
      }
     }
    }
    $q26+=$pad26
   }
  }
 }
 $chunks26 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V26_Chunks.csv')
 if($palette26.Count){$palette26 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V26_Palettes.csv')}else{'MeshOffset,Tag,Offset,Width,Count,BoneIds,Status' | Set-Content (Join-Path $dest 'V26_Palettes.csv')}
 $audit26=@(foreach($b26 in $matrixRows){
  $g26=[double[]]$world[[int]$b26.Id];$inv26=Invert24 $g26;$id26=Multiply24 $inv26 $g26
  $err26=0.0
  for($j26=0;$j26 -lt 16;$j26++){
   $target26=0;if($j26%5 -eq 0){$target26=1}
   $err26=[math]::Max($err26,[math]::Abs($id26[$j26]-$target26))
  }
  if([double]::IsNaN($err26) -or $err26 -gt 0.0001){throw "Inverse identity failed at $($b26.Id)"}
  [pscustomobject]@{Id=$b26.Id;Name=$b26.Name;IdentityError=$err26;Status='Mathematical inverse only'}
 })
 $audit26 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V26_Bind_Audit.csv')
 @("Mesh groups: $($usage26.Count)","Chunk records: $($chunks26.Count)","Structural palette candidates: $($palette26.Count)","Inverse identity checks: $($audit26.Count)",'Palette search covers mesh child chunks excluding STR and STMS, big-endian widths 1/2/4, selected header skips. No candidate is automatically accepted. Original bind matrices and deformation remain unverified.') | Set-Content (Join-Path $dest 'V26_Status.txt')


 $stage='V27 named envelope decoding and exact weight crosscheck'
 $boneByName27=New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
 foreach($bone27 in $bones){if($boneByName27.ContainsKey($bone27.Name)){throw 'Duplicate skeleton name'};$boneByName27.Add($bone27.Name,[int]$bone27.Id)}
 $expected27=@{}
 foreach($row27 in Import-Csv (Join-Path $dest 'V25_Skin_Candidates.csv')){
  for($k27=0;$k27 -lt 4;$k27++){
   $w27=[int]$row27.("W"+$k27);if($w27 -eq 0){continue}
   $key27="$($row27.MeshOffset):$($row27.Vertex):$($row27.("I"+$k27))"
   if($expected27.ContainsKey($key27)){throw 'Duplicate active vertex slot'}
   $expected27[$key27]=$w27
  }
 }
 $expectedCount27=$expected27.Count
 $slots27=@{};$pal27=New-Object 'System.Collections.Generic.List[object]'
 $wrb27=@(Get-ChildItem -LiteralPath $geo -File -Filter '*_wrb.bin')
 if($wrb27.Count -ne 1){throw 'Expected one WRB resource'}
 $raw27=[IO.File]::ReadAllBytes($wrb27[0].FullName)
 $out27=New-Object IO.StreamWriter((Join-Path $dest 'V27_Skin_Global.csv'),$false,[Text.Encoding]::ASCII)
 try{
  $out27.WriteLine('MeshOffset,Vertex,PaletteSlot,BoneId,WeightByte')
  foreach($chunk27 in $chunks26){
   if($chunk27.Tag -ne 'ENVD'){continue}
   $mesh27=[string]$chunk27.MeshOffset
   if(!$slots27.ContainsKey($mesh27)){$slots27[$mesh27]=0}
   $slot27=[int]$slots27[$mesh27];$slots27[$mesh27]=$slot27+1
   $p27=[int]$chunk27.Offset+16;$size27=[int]$chunk27.Size-16
   if($size27 -lt 16 -or $p27+$size27 -gt $raw27.Length){throw 'Invalid envelope bounds'}
   $nameOff27=BE16 $raw27 $p27
   $count27=BE16 $raw27 ($p27+2)
   $idxOff27=BE16 $raw27 ($p27+4)
   $wtOff27=BE16 $raw27 ($p27+6)
   $wtCount27=BE16 $raw27 ($p27+8)
   while($wtOff27 -lt $idxOff27+2*$count27){$wtOff27+=65536}
   if($nameOff27 -lt 16 -or $idxOff27 -le $nameOff27 -or $count27 -ne $wtCount27 -or $wtOff27+$count27 -gt $size27){throw 'Invalid envelope layout'}
   $name27=[Text.Encoding]::ASCII.GetString($raw27,$p27+$nameOff27,$idxOff27-$nameOff27).Split([char]0)[0]
   if(!$boneByName27.ContainsKey($name27)){throw "Unknown envelope bone $name27"}
   $id27=$boneByName27[$name27]
   for($j27=0;$j27 -lt $count27;$j27++){
    $vertex27=BE16 $raw27 ($p27+$idxOff27+2*$j27)
    $weight27=[int]$raw27[$p27+$wtOff27+$j27]
    $key27="${mesh27}:${vertex27}:${slot27}"
    if(!$expected27.ContainsKey($key27) -or $expected27[$key27] -ne $weight27){throw "Envelope and vertex weight disagree at $key27"}
    $expected27.Remove($key27)
    $out27.WriteLine("$mesh27,$vertex27,$slot27,$id27,$weight27")
   }
   $pal27.Add([pscustomobject]@{MeshOffset=$mesh27;PaletteSlot=$slot27;BoneId=$id27;BoneName=$name27;Influences=$count27})
  }
 }finally{$out27.Dispose()}
 if($expected27.Count -ne 0 -or $slots27.Count -ne $usage26.Count){throw 'Incomplete envelope coverage'}
 $pal27 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V27_Palette.csv')
 @("Mesh groups: $($slots27.Count)","Named envelopes: $($pal27.Count)","Exactly matched influences: $expectedCount27",'ENVD palette order, skeleton names, vertex indices and weight bytes agree. Original bind matrices, position dequantization and deformation still require validation.') | Set-Content (Join-Path $dest 'V27_Status.txt')


 $stage='V28 weighted deformation candidate'
 # OBJ order is checked against the original packed vertex streams before skinning.
 $base28=@{};$cursor28=0
 # The clean OBJ groups all vertices before object declarations. Use the original UV OBJ for offsets.
 foreach($line28 in [IO.File]::ReadLines($uvObj)){
  if($line28 -match '^o .+_(\d+)$'){
   if($base28.ContainsKey($Matches[1])){throw 'Duplicate source mesh identifier'}
   $base28[$Matches[1]]=$cursor28
  }
  if($line28.StartsWith('v ')){$cursor28++}
 }
 if($cursor28 -ne $points.Count){throw 'Source and clean OBJ vertex counts differ'}
 foreach($st28 in @($streamRows | Where-Object {$_.BoundsValid -and $_.Stride -ge 28})){
  $key28=[string]$st28.MeshOffset
  if(!$base28.ContainsKey($key28)){throw "Missing OBJ mesh $key28"}
  $buf28=[IO.File]::ReadAllBytes((Join-Path $geo $st28.File))
  for($j28=0;$j28 -lt $st28.Count;$j28++){
   $pt28=$points[$base28[$key28]+$j28];$off28=$j28*$st28.Stride
   $xyz28=@($pt28.X,$pt28.Y,$pt28.Z)
   for($k28=0;$k28 -lt 3;$k28++){
    if([math]::Abs($xyz28[$k28]-(SignedBE16 $buf28 ($off28+2*$k28))/32767.0) -gt 0.000002){throw "OBJ position mismatch at $key28/$j28"}
   }
  }
 }
 $influences28=New-Object 'System.Collections.Generic.List[object]'
 $sums28=New-Object int[] $points.Count
 foreach($r28 in Import-Csv (Join-Path $dest 'V27_Skin_Global.csv')){
  $idx28=[int]$base28[[string]$r28.MeshOffset]+[int]$r28.Vertex
  $boneId28=[int]$r28.BoneId;$weight28=[int]$r28.WeightByte
  if($idx28 -lt 0 -or $idx28 -ge $points.Count -or $boneId28 -lt 0 -or $boneId28 -ge $bones.Count){throw 'Influence bounds failed'}
  $sums28[$idx28]+=$weight28
  $influences28.Add([pscustomobject]@{Vertex=$idx28;Bone=$boneId28;Weight=$weight28/255.0})
 }
 if(@($sums28 | Where-Object {$_ -ne 255}).Count){throw 'Weight normalization failed'}
 # Candidate coordinate fit from V25, not original bind data.
 $fit28=[double[]]@($factor25,0,0,0,0,$factor25,0,0,0,0,$factor25,0,0,$shift25,0,1)
 $bind28=New-Object 'System.Collections.Generic.List[object]'
 $inverse28=New-Object 'System.Collections.Generic.List[object]'
 foreach($g28 in $world){$m28=Multiply24 $g28 $fit28;$bind28.Add($m28);$inverse28.Add((Invert24 $m28))}
 $audit28=@()
 foreach($pose28 in @(@{Name='Rest';Bone='';Angle=0},@{Name='LeftLeg';Bone='L_femur';Angle=15},@{Name='RightLeg';Bone='R_femur';Angle=-15},@{Name='LeftShoulder';Bone='L_collar';Angle=15})){
  $target28=-1
  if($pose28.Bone){$match28=@($bones | Where-Object {$_.Name -ceq $pose28.Bone});if($match28.Count -ne 1){throw "Missing pose bone $($pose28.Bone)"};$target28=[int]$match28[0].Id}
  $posed28=New-Object 'System.Collections.Generic.List[object]'
  $skin28=New-Object 'System.Collections.Generic.List[object]'
  foreach($b28 in $bones){
   $id28=[int]$b28.Id;$parent28=[int]$b28.Parent
   $local28=$bind28[$id28]
   if($parent28 -ge 0){$local28=Multiply24 $local28 $inverse28[$parent28]}
   if($id28 -eq $target28){
    $a28=$pose28.Angle*[math]::PI/180;$c28=[math]::Cos($a28);$sin28=[math]::Sin($a28)
    $rot28=[double[]]@(1,0,0,0,0,$c28,$sin28,0,0,(-$sin28),$c28,0,0,0,0,1)
    $local28=Multiply24 $rot28 $local28
   }
   if($parent28 -ge 0){$local28=Multiply24 $local28 $posed28[$parent28]}
   $posed28.Add($local28);$skin28.Add((Multiply24 $inverse28[$id28] $local28))
  }
  $coords28=New-Object double[] ($points.Count*3)
  foreach($inf28 in $influences28){
   $v28=$inf28.Vertex;$p28=$points[$v28];$m28=$skin28[$inf28.Bone];$w28=$inf28.Weight
   for($k28=0;$k28 -lt 3;$k28++){$coords28[3*$v28+$k28]+=$w28*($p28.X*$m28[$k28]+$p28.Y*$m28[4+$k28]+$p28.Z*$m28[8+$k28]+$m28[12+$k28])}
  }
  $max28=0.0;$moved28=0
  for($j28=0;$j28 -lt $points.Count;$j28++){
   $p28=$points[$j28];$dx28=$coords28[3*$j28]-$p28.X;$dy28=$coords28[3*$j28+1]-$p28.Y;$dz28=$coords28[3*$j28+2]-$p28.Z
   $d28=[math]::Sqrt($dx28*$dx28+$dy28*$dy28+$dz28*$dz28)
   if([double]::IsNaN($d28) -or [double]::IsInfinity($d28)){throw 'Nonfinite posed vertex'}
   $max28=[math]::Max($max28,$d28);if($d28 -gt 0.00001){$moved28++}
  }
  if($target28 -eq -1 -and $max28 -gt 0.00001){throw 'Rest identity failed'}
  $obj28=Join-Path $dest ('V28_'+$pose28.Name+'.obj')
  $writer28=New-Object IO.StreamWriter($obj28,$false,[Text.Encoding]::ASCII)
  try{
   $j28=0
   foreach($line28 in [IO.File]::ReadLines((Join-Path $dest 'c001_clean_candidate.obj'))){
    if($line28.StartsWith('v ')){$writer28.WriteLine([string]::Format($culture,'v {0:F7} {1:F7} {2:F7}',$coords28[3*$j28],$coords28[3*$j28+1],$coords28[3*$j28+2]));$j28++}
    elseif($line28.StartsWith('f ')){$writer28.WriteLine('f '+(($line28.Substring(2).Split(' ') | ForEach-Object {$_.Split('/')[0]}) -join ' '))}
    elseif($line28.StartsWith('o ')){$writer28.WriteLine($line28)}
   }
  }finally{$writer28.Dispose()}
  $audit28+=[pscustomobject]@{Pose=$pose28.Name;Bone=$pose28.Bone;Angle=$pose28.Angle;MovedVertices=$moved28;MaxDisplacement=$max28;Status='Candidate fitted bind'}
 }
 $audit28 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V28_Pose_Audit.csv')
 'Weighted linear skinning with fitted candidate bind matrices. Rest identity is a mathematical check, not proof of original bind accuracy. OBJ poses omit normals and materials for geometry inspection. Original animation and PS2 execution remain unresolved.' | Set-Content (Join-Path $dest 'V28_Status.txt')


 $stage='V29 posed geometry previews and distortion audit'
 $stats29=@()
 foreach($name29 in @('Rest','LeftLeg','RightLeg','LeftShoulder')){
  $pv29=New-Object 'System.Collections.Generic.List[double[]]'
  foreach($line29 in [IO.File]::ReadLines((Join-Path $dest ('V28_'+$name29+'.obj')))){
   if($line29.StartsWith('v ')){$t29=$line29.Split(' ');$pv29.Add([double[]]@([double]::Parse($t29[1],$culture),[double]::Parse($t29[2],$culture),[double]::Parse($t29[3],$culture)))}
  }
  if($pv29.Count -ne $verts.Count){throw 'Pose vertex count mismatch'}
  [FFXPreview10]::Render($pv29.ToArray(),$clean.ToArray(),(Join-Path $dest ('V29_'+$name29+'_Front.png')),0)
  [FFXPreview10]::Render($pv29.ToArray(),$clean.ToArray(),(Join-Path $dest ('V29_'+$name29+'_ThreeQuarter.png')),0.65)
  $norm29=New-Object double[] ($pv29.Count*3)
  $ratios29=New-Object 'System.Collections.Generic.List[double]'
  $collapsed29=0;$stretched29=0;$short29=0
  foreach($f29 in $clean){
   $a29=$pv29[$f29[0]];$b29=$pv29[$f29[1]];$c29=$pv29[$f29[2]]
   $ux29=$b29[0]-$a29[0];$uy29=$b29[1]-$a29[1];$uz29=$b29[2]-$a29[2]
   $vx29=$c29[0]-$a29[0];$vy29=$c29[1]-$a29[1];$vz29=$c29[2]-$a29[2]
   $cross29=@(($uy29*$vz29-$uz29*$vy29),($uz29*$vx29-$ux29*$vz29),($ux29*$vy29-$uy29*$vx29))
   foreach($idx29 in $f29){for($k29=0;$k29 -lt 3;$k29++){$norm29[3*$idx29+$k29]+=$cross29[$k29]}}
   for($e29=0;$e29 -lt 3;$e29++){
    $i29=$f29[$e29];$j29=$f29[($e29+1)%3];$before29=0.0;$after29=0.0
    for($k29=0;$k29 -lt 3;$k29++){
     $d29=$verts[$i29][$k29]-$verts[$j29][$k29];$before29+=$d29*$d29
     $d29=$pv29[$i29][$k29]-$pv29[$j29][$k29];$after29+=$d29*$d29
    }
    if($before29 -lt 1e-12){$short29++;continue}
    $ratio29=[math]::Sqrt($after29/$before29);$ratios29.Add($ratio29)
    if($ratio29 -gt 2){$stretched29++};if($ratio29 -lt 0.5){$collapsed29++}
   }
  }
  $ratios29.Sort();if(!$ratios29.Count){throw 'No measurable edges'}
  $fallback29=0
  $w29=New-Object IO.StreamWriter((Join-Path $dest ('V29_'+$name29+'_Normals.obj')),$false,[Text.Encoding]::ASCII)
  try{
   foreach($p29 in $pv29){$w29.WriteLine([string]::Format($culture,'v {0:F7} {1:F7} {2:F7}',$p29[0],$p29[1],$p29[2]))}
   for($i29=0;$i29 -lt $pv29.Count;$i29++){
    $x29=$norm29[3*$i29];$y29=$norm29[3*$i29+1];$z29=$norm29[3*$i29+2];$len29=[math]::Sqrt($x29*$x29+$y29*$y29+$z29*$z29)
    if($len29 -lt 1e-12){$fallback29++;$w29.WriteLine('vn 0 1 0')}else{$w29.WriteLine([string]::Format($culture,'vn {0:F8} {1:F8} {2:F8}',($x29/$len29),($y29/$len29),($z29/$len29)))}
   }
   foreach($f29 in $clean){$tokens29=@(foreach($i29 in $f29){$j29=$i29+1;"$j29//$j29"});$w29.WriteLine('f '+($tokens29 -join ' '))}
  }finally{$w29.Dispose()}
  $stats29+=[pscustomobject]@{Pose=$name29;EdgeSamples=$ratios29.Count;SkippedShortEdges=$short29;MinRatio=$ratios29[0];P95Ratio=$ratios29[[int][math]::Floor(0.95*($ratios29.Count-1))];MaxRatio=$ratios29[$ratios29.Count-1];Over2x=$stretched29;UnderHalf=$collapsed29;FallbackNormals=$fallback29}
 }
 $stats29 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V29_Distortion.csv')
 'Solid geometry previews and area-weighted normals; edge ratios count triangle edge occurrences, not unique edges. Thresholds are diagnostic only. Original bind matrices, materials and animation remain unresolved.' | Set-Content (Join-Path $dest 'V29_Status.txt')


 $stage='V30 textured pose exports and distortion localization'
 $folder30=Join-Path $dest 'V30_Textured_Poses'
 New-Item -ItemType Directory -Path $folder30 | Out-Null
 Copy-Item -LiteralPath (Join-Path $materialFolder 'candidate.mtl') -Destination $folder30
 foreach($row30 in $materialRows){Copy-Item -LiteralPath (Join-Path $materialFolder ($row30.ColorCandidate+'.png')) -Destination $folder30}
 $bitmaps30=New-Object 'System.Collections.Generic.List[System.Drawing.Bitmap]'
 $audit30=New-Object 'System.Collections.Generic.List[object]'
 $badEdges30=New-Object 'System.Collections.Generic.List[object]'
 try{
  foreach($row30 in $materialRows){$bitmaps30.Add([System.Drawing.Bitmap]::new((Join-Path $folder30 ($row30.ColorCandidate+'.png'))))}
  foreach($name30 in @('Rest','LeftLeg','RightLeg','LeftShoulder')){
   $pos30=New-Object 'System.Collections.Generic.List[double[]]'
   $normal30=New-Object 'System.Collections.Generic.List[string]'
   foreach($ln30 in [IO.File]::ReadLines((Join-Path $dest ('V29_'+$name30+'_Normals.obj')))){
    if($ln30.StartsWith('v ')){$t30=$ln30.Split(' ');$pos30.Add([double[]]@([double]::Parse($t30[1],$culture),[double]::Parse($t30[2],$culture),[double]::Parse($t30[3],$culture)))}
    elseif($ln30.StartsWith('vn ')){$normal30.Add($ln30)}
   }
   if($pos30.Count -ne $pv.Count -or $normal30.Count -ne $pv.Count){throw 'Pose attribute count mismatch'}
   $w30=New-Object IO.StreamWriter((Join-Path $folder30 ($name30+'.obj')),$false,[Text.Encoding]::ASCII)
   $vi30=0;$ni30=0;$fi30=0
   try{
    foreach($ln30 in [IO.File]::ReadLines($targetObj)){
     if($ln30.StartsWith('v ')){$p30=$pos30[$vi30];$w30.WriteLine([string]::Format($culture,'v {0:F7} {1:F7} {2:F7}',$p30[0],$p30[1],$p30[2]));$vi30++}
     elseif($ln30.StartsWith('vn ')){$w30.WriteLine($normal30[$ni30]);$ni30++}
     else{$w30.WriteLine($ln30);if($ln30.StartsWith('f ')){$fi30++}}
    }
   }finally{$w30.Dispose()}
   if($vi30 -ne $pv.Count -or $ni30 -ne $pv.Count -or $fi30 -ne $pf.Count){throw 'Textured export coverage failed'}
   foreach($view30 in @(@{Name='Front';Angle=0.0},@{Name='ThreeQuarter';Angle=0.65})){
    [FFXPreview17]::Render($pos30.ToArray(),$pt.ToArray(),$pf.ToArray(),$bitmaps30.ToArray(),(Join-Path $dest ('V30_'+$name30+'_'+$view30.Name+'.png')),$view30.Angle,$false,$true,$false)
   }
   $seen30=New-Object 'System.Collections.Generic.HashSet[string]'
   foreach($f30 in $pf){
    for($e30=0;$e30 -lt 3;$e30++){
     $i30=$f30[$e30];$j30=$f30[($e30+1)%3]
     $key30=([string][math]::Min($i30,$j30))+':'+([string][math]::Max($i30,$j30))
     if(!$seen30.Add($key30)){continue}
     $before30=0.0;$after30=0.0
     for($k30=0;$k30 -lt 3;$k30++){
      $d30=$pv[$i30][$k30]-$pv[$j30][$k30];$before30+=$d30*$d30
      $d30=$pos30[$i30][$k30]-$pos30[$j30][$k30];$after30+=$d30*$d30
     }
     if($before30 -lt 1e-12){continue}
     $ratio30=[math]::Sqrt($after30/$before30)
     if($ratio30 -lt 0.5 -or $ratio30 -gt 1.5){$badEdges30.Add([pscustomobject]@{Pose=$name30;VertexA=$i30;VertexB=$j30;MaterialIndex=$f30[6];Ratio=$ratio30;RestLength=[math]::Sqrt($before30);PoseLength=[math]::Sqrt($after30)})}
    }
   }
   $audit30.Add([pscustomobject]@{Pose=$name30;Vertices=$vi30;Normals=$ni30;Faces=$fi30;UniqueEdges=$seen30.Count;Status='Candidate material export'})
  }
 }finally{foreach($bm30 in $bitmaps30){$bm30.Dispose()}}
 $audit30 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V30_Export_Audit.csv')
 if($badEdges30.Count){$badEdges30 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V30_Distorted_Edges.csv')}else{'Pose,VertexA,VertexB,MaterialIndex,Ratio,RestLength,PoseLength' | Set-Content (Join-Path $dest 'V30_Distorted_Edges.csv')}
 Compress-Archive -Path (Join-Path $folder30 '*') -DestinationPath (Join-Path $dest 'V30_Textured_Poses.zip') -Force
 'Original candidate UVs and material groups retained; posed normals restored. Previews use opaque candidate color maps and illustrative lighting. Distorted edges localized, not corrected. Original bind matrices and texture semantics remain unresolved.' | Set-Content (Join-Path $dest 'V30_Status.txt')


 $stage='V31 distortion bone attribution and pivot sensitivity'
 $edges31=@(Import-Csv (Join-Path $dest 'V30_Distorted_Edges.csv'))
 $byVertex31=@{}
 foreach($inf31 in $influences28){$key31=[int]$inf31.Vertex;if(!$byVertex31.ContainsKey($key31)){$byVertex31[$key31]=New-Object 'System.Collections.Generic.List[object]'};$byVertex31[$key31].Add($inf31)}
 $attrib31=@(foreach($edge31 in $edges31){
  foreach($vertex31 in @([int]$edge31.VertexA,[int]$edge31.VertexB)){
   foreach($inf31 in $byVertex31[$vertex31]){
    [pscustomobject]@{Pose=$edge31.Pose;VertexA=$edge31.VertexA;VertexB=$edge31.VertexB;Ratio=$edge31.Ratio;Vertex=$vertex31;BoneId=$inf31.Bone;BoneName=$bones[$inf31.Bone].Name;Weight=$inf31.Weight}
   }
  }
 })
 if($attrib31.Count){$attrib31 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V31_Bone_Attribution.csv')}else{'Pose,VertexA,VertexB,Ratio,Vertex,BoneId,BoneName,Weight' | Set-Content (Join-Path $dest 'V31_Bone_Attribution.csv')}
 # Compare small world-space pivot offsets at identical angles. Never overwrite baseline.
 $unique31=New-Object 'System.Collections.Generic.List[int[]]'
 $seen31=New-Object 'System.Collections.Generic.HashSet[string]'
 foreach($f31 in $pf){for($e31=0;$e31 -lt 3;$e31++){
  $i31=$f31[$e31];$j31=$f31[($e31+1)%3];$key31=([string][math]::Min($i31,$j31))+':'+([string][math]::Max($i31,$j31))
  if($seen31.Add($key31)){$unique31.Add([int[]]@($i31,$j31))}
 }}
 $audit31=New-Object 'System.Collections.Generic.List[object]'
 foreach($pose31 in @(@{Name='LeftLeg';Bone='L_femur';Angle=15},@{Name='RightLeg';Bone='R_femur';Angle=-15},@{Name='LeftShoulder';Bone='L_collar';Angle=15})){
  $target31=[int](@($bones | Where-Object {$_.Name -ceq $pose31.Bone})[0].Id)
  $affected31=New-Object 'System.Collections.Generic.HashSet[int]'
  foreach($bone31 in $bones){if($bone31.Id -eq $target31 -or $affected31.Contains([int]$bone31.Parent)){[void]$affected31.Add([int]$bone31.Id)}}
  $weights31=New-Object double[] $pv.Count
  foreach($inf31 in $influences28){if($affected31.Contains([int]$inf31.Bone)){$weights31[$inf31.Vertex]+=$inf31.Weight}}
  $base31=New-Object 'System.Collections.Generic.List[double[]]'
  foreach($ln31 in [IO.File]::ReadLines((Join-Path $dest ('V28_'+$pose31.Name+'.obj')))){if($ln31.StartsWith('v ')){$t31=$ln31.Split(' ');$base31.Add([double[]]@([double]::Parse($t31[1],$culture),[double]::Parse($t31[2],$culture),[double]::Parse($t31[3],$culture)))}}
  if($base31.Count -ne $pv.Count){throw 'V31 baseline vertex count mismatch'}
  $best31=[double]::PositiveInfinity;$bestPos31=$null;$bestLabel31=''
  # A uniform translation of the rotating subtree is equivalent to a candidate pivot correction perpendicular to its rotation axis.
  foreach($delta31 in @(@{Y=0.0;Z=0.0},@{Y=-0.005;Z=0.0},@{Y=0.005;Z=0.0},@{Y=0.0;Z=-0.005},@{Y=0.0;Z=0.005},@{Y=-0.01;Z=0.0},@{Y=0.01;Z=0.0},@{Y=0.0;Z=-0.01},@{Y=0.0;Z=0.01})){
   $pos31=New-Object 'System.Collections.Generic.List[double[]]'
   for($i31=0;$i31 -lt $pv.Count;$i31++){$p31=$base31[$i31];$pos31.Add([double[]]@($p31[0],($p31[1]+$weights31[$i31]*$delta31.Y),($p31[2]+$weights31[$i31]*$delta31.Z)))}
   $bad31=0;$score31=0.0;$min31=[double]::PositiveInfinity;$max31=0.0
   foreach($edge31 in $unique31){
    $i31=$edge31[0];$j31=$edge31[1];$r31=0.0;$p31=0.0
    for($k31=0;$k31 -lt 3;$k31++){$d31=$pv[$i31][$k31]-$pv[$j31][$k31];$r31+=$d31*$d31;$d31=$pos31[$i31][$k31]-$pos31[$j31][$k31];$p31+=$d31*$d31}
    if($r31 -lt 1e-12){continue}
    $ratio31=[math]::Sqrt($p31/$r31);$min31=[math]::Min($min31,$ratio31);$max31=[math]::Max($max31,$ratio31)
    if($ratio31 -lt 0.5 -or $ratio31 -gt 1.5){$bad31++}
    $score31+=[math]::Pow($ratio31-1,2)
   }
   $label31=([string]$delta31.Y)+','+([string]$delta31.Z)
   $audit31.Add([pscustomobject]@{Pose=$pose31.Name;DeltaY=$delta31.Y;DeltaZ=$delta31.Z;BadEdges=$bad31;MinRatio=$min31;MaxRatio=$max31;SquaredStrain=$score31})
   if($score31 -lt $best31){$best31=$score31;$bestPos31=$pos31;$bestLabel31=$label31}
  }
  [FFXPreview10]::Render($bestPos31.ToArray(),$clean.ToArray(),(Join-Path $dest ('V31_'+$pose31.Name+'_Candidate.png')),0.65)
  ($pose31.Name+': '+$bestLabel31) | Add-Content (Join-Path $dest 'V31_Selected.txt')
 }
 $audit31 | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $dest 'V31_Pivot_Trials.csv')
 'Bone attribution and nine fixed-angle subtree translation trials per pose. Lowest total squared edge strain selected for comparison only; not proof of original bind data. Baseline models preserved. Texture decoding remains candidate.' | Set-Content (Join-Path $dest 'V31_Status.txt')

 $stage='V31 packaging'
 $oldError=Join-Path $dest 'V31_Error.txt'
 if(Test-Path -LiteralPath $oldError){Remove-Item -LiteralPath $oldError -Force}
 $used=(Get-ChildItem -LiteralPath $dest -Recurse -File | Measure-Object Length -Sum).Sum
 if($used -gt 240000000){throw 'Output exceeds conservative packaging budget'}
 $diagnostics=@('Texture_Report.csv','Texture_Quality.csv','Geometry_Headers.csv','Resource_Signatures.csv','Resource_Parts.csv','Extraction_Report.txt','Textures.zip','Mesh_Chunks.csv','Mesh_Streams.csv','Geometry.zip','OBJ_Report.csv','c001_packed.obj','Full_Textures.zip','UV_Report.csv','c001_uv_candidate.obj','Raw_Textures.zip','c001_normals_candidate.obj','c001_neutral.mtl','V9_Texture_Validation.csv','V9_Wireframe.png','c001_clean_candidate.obj','V10_Solid_Front.png','V10_Solid_ThreeQuarter.png','V10_Texture_Resize.csv','V10_Texture_Candidates.zip','V11_GS_Report.csv','V11_GS_Linear.zip','V11_DDS.zip','V11_Status.txt','c001_v11_candidate.obj','V12_Texture_Roundtrip.csv','V12_Skeleton_Evidence.csv','V12_Status.txt','V13_Reduction.txt','c001_v13_reduced.obj','c001_v14_compact.obj','V14_Reduced_Front.png','V14_Reduced_ThreeQuarter.png','V14_Compaction.csv','V14_Status.txt','V15_Texture_Names.csv','V15_Shader_References.csv','V15_Named_Textures.zip','V15_Status.txt','V16_Material_Candidates.csv','V16_Textured_Candidate.zip','V16_Status.txt','V17_Front_DirectV.png','V17_Front_FlipV.png','V17_ThreeQuarter_DirectV.png','V17_ThreeQuarter_FlipV.png','V17_Side_DirectV.png','V17_Side_FlipV.png','V17_Rear_DirectV.png','V17_Rear_FlipV.png','V17_Status.txt','V18_Shaded_Front.png','V18_Shaded_ThreeQuarter.png','V18_Shaded_Rear.png','V18_Head.png','V18_Alpha_Audit.csv','V18_Status.txt','V19_Hair_Red_Direct.png','V19_Hair_Red_Inverse.png','V19_Hair_Blue_Direct.png','V19_Hair_Blue_Inverse.png','V19_Mask_Report.csv','V19_Status.txt','V20_Red_64.png','V20_Red_96.png','V20_Red_160.png','V20_Red_192.png','V20_Blue_64.png','V20_Blue_96.png','V20_Blue_160.png','V20_Blue_192.png','V20_Smooth_Head.png','V20_Smooth_Body.png','V20_Status.txt','V21_Blend_Red_Head.png','V21_Blend_Red_Front.png','V21_Blend_Blue_Head.png','V21_Blend_Blue_Front.png','V21_Status.txt','V22_Normal_Audit.csv','V22_Normal_References.csv','V22_Skeleton_Raw.bin','V22_Skeleton_Report.csv','V22_Status.txt','V23_Bones.csv','V23_Bones.json','V23_Status.txt','V24_Matrices.csv','V24_Front.png','V24_Side.png','V24_ThreeQuarter.png','V24_Status.txt','V25_Aligned_Bones.csv','V25_Alignment.txt','V25_Aligned_Front.png','V25_Aligned_Side.png','V25_Aligned_ThreeQuarter.png','V25_Skin_Candidates.csv','V25_Skin_Audit.csv','V25_Status.txt','V26_Chunks.csv','V26_Palettes.csv','V26_Bind_Audit.csv','V26_Status.txt','V27_Palette.csv','V27_Skin_Global.csv','V27_Status.txt','V28_Rest.obj','V28_LeftLeg.obj','V28_RightLeg.obj','V28_LeftShoulder.obj','V28_Pose_Audit.csv','V28_Status.txt','V29_Distortion.csv','V29_Status.txt','V29_Rest_Front.png','V29_Rest_ThreeQuarter.png','V29_Rest_Normals.obj','V29_LeftLeg_Front.png','V29_LeftLeg_ThreeQuarter.png','V29_LeftLeg_Normals.obj','V29_RightLeg_Front.png','V29_RightLeg_ThreeQuarter.png','V29_RightLeg_Normals.obj','V29_LeftShoulder_Front.png','V29_LeftShoulder_ThreeQuarter.png','V29_LeftShoulder_Normals.obj','V30_Export_Audit.csv','V30_Distorted_Edges.csv','V30_Textured_Poses.zip','V30_Status.txt','V30_Rest_Front.png','V30_Rest_ThreeQuarter.png','V30_LeftLeg_Front.png','V30_LeftLeg_ThreeQuarter.png','V30_RightLeg_Front.png','V30_RightLeg_ThreeQuarter.png','V30_LeftShoulder_Front.png','V30_LeftShoulder_ThreeQuarter.png','V31_Bone_Attribution.csv','V31_Pivot_Trials.csv','V31_Selected.txt','V31_Status.txt','V31_LeftLeg_Candidate.png','V31_RightLeg_Candidate.png','V31_LeftShoulder_Candidate.png') | ForEach-Object {Join-Path $dest $_}
 Compress-Archive -LiteralPath $diagnostics -DestinationPath (Join-Path $dest 'V31_Diagnostics.zip') -Force
 $finalBytes=(Get-ChildItem -LiteralPath $dest -Recurse -File | Measure-Object Length -Sum).Sum
 if($finalBytes -gt 500000000){throw 'Final output exceeds 500 MB'}
 Start-Process explorer.exe -ArgumentList ('"'+$dest+'"')
} catch {
 $message="ERROR at $stage : $($_.Exception.Message)`r`n$($_.InvocationInfo.PositionMessage)`r`n$($_.ScriptStackTrace)"
 Write-Host $message -ForegroundColor Red
 if($dest -and (Test-Path -LiteralPath $dest)){try{$message | Set-Content (Join-Path $dest 'V31_Error.txt');Start-Process explorer.exe -ArgumentList ('"'+$dest+'"')}catch{Write-Warning $_.Exception.Message}}
 exit 1
}
