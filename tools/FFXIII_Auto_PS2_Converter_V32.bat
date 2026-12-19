@echo off
setlocal DisableDelayedExpansion
title Fabula Nova Decristalis - V32 Diagnostics
set "V32_SCRIPT=%~f0"
set "V32_INPUT=%~1"
echo ======================================================
echo V32 - Report validation and quality gate
echo ======================================================
echo This tool reads existing diagnostics only.
echo No game installation, assets, or original files are changed.
echo.
where py.exe >nul 2>nul
if errorlevel 1 goto python_exe
py -3 -c "import sys; sys.exit(0 if sys.version_info >= (3,8) else 1)" >nul 2>nul
if errorlevel 1 goto python_exe
py -3 -c "import os; p=os.environ['V32_SCRIPT']; s=open(p,encoding='utf-8-sig').read().split('\n# V32 PYTHON PAYLOAD\n',1)[1]; exec(compile(s,p,'exec'))"
set "V32_RC=%ERRORLEVEL%"
goto done
:python_exe
where python.exe >nul 2>nul
if errorlevel 1 goto no_python
python.exe -c "import sys; sys.exit(0 if sys.version_info >= (3,8) else 1)" >nul 2>nul
if errorlevel 1 goto no_python
python.exe -c "import os; p=os.environ['V32_SCRIPT']; s=open(p,encoding='utf-8-sig').read().split('\n# V32 PYTHON PAYLOAD\n',1)[1]; exec(compile(s,p,'exec'))"
set "V32_RC=%ERRORLEVEL%"
goto done
:no_python
echo [ERROR] Python 3.8 or newer is required.
echo Install Python 3 from python.org, enable Add Python to PATH, then retry.
set "V32_RC=1"
goto done
:done
echo.
echo V32 exited with code %V32_RC%.
pause
exit /b %V32_RC%
# V32 PYTHON PAYLOAD
"""Read-only, generic validation of an existing mesh/texture diagnostic report set."""
import collections
import csv
import datetime
import hashlib
import io
import json
import math
import os
from pathlib import Path
import sys
import tempfile
import zipfile

BUILD = "V32.1"
LIMIT = 16 * 1024 * 1024
OUTPUT_LIMIT = 500_000_000
LOW, HIGH = 0.5, 1.5
FILES = (
    "V30_Export_Audit.csv", "V30_Distorted_Edges.csv",
    "V31_Pivot_Trials.csv", "V31_Selected.txt",
    "V31_Bone_Attribution.csv", "V26_Bind_Audit.csv",
    "V27_Skin_Global.csv", "V12_Texture_Roundtrip.csv",
    "Texture_Report.csv",
)

class EvidenceError(ValueError):
    pass

def require(test, message):
    if not test:
        raise EvidenceError(message)

def number(value, field):
    try:
        result = float(value)
        require(math.isfinite(result), f"{field}: non-finite number")
        return result
    except (TypeError, ValueError, OverflowError) as exc:
        raise EvidenceError(f"{field}: invalid number {value!r}") from exc

def integer(value, field, minimum=0):
    try:
        result = int(value)
        require(result >= minimum, f"{field}: below {minimum}")
        return result
    except (TypeError, ValueError, OverflowError) as exc:
        raise EvidenceError(f"{field}: invalid integer {value!r}") from exc

def close(a, b, tol=1e-8):
    return math.isclose(a, b, rel_tol=tol, abs_tol=tol)

def flag(value):
    require(value.lower() in ("true", "false"), f"Invalid boolean {value!r}")
    return value.lower() == "true"

def read_reports(source):
    reports = {}
    if source.is_file():
        with zipfile.ZipFile(source) as archive:
            entries = collections.defaultdict(list)
            for info in archive.infolist():
                if not info.is_dir():
                    entries[info.filename.replace("\\", "/").rsplit("/", 1)[-1].lower()].append(info)
            for name in FILES:
                matches = entries[name.lower()]
                require(len(matches) == 1, f"{name}: expected exactly one entry, found {len(matches)}")
                info = matches[0]
                require(info.file_size <= LIMIT, f"{name}: report exceeds 16 MiB")
                # Read only requested report bytes; zipfile validates the CRC.
                reports[name] = archive.read(info)
    else:
        entries = collections.defaultdict(list)
        for path in source.iterdir():
            if path.is_file():
                entries[path.name.lower()].append(path)
        for name in FILES:
            matches = entries[name.lower()]
            require(len(matches) == 1, f"{name}: expected exactly one file, found {len(matches)}")
            with matches[0].open("rb") as stream:
                reports[name] = stream.read(LIMIT + 1)
            require(len(reports[name]) <= LIMIT, f"{name}: report exceeds 16 MiB")
    return reports

def table(reports, name, columns, allow_empty=False):
    data = reports[name].decode("utf-8-sig")
    reader = csv.DictReader(io.StringIO(data, newline=""), strict=True)
    require(reader.fieldnames is not None, f"{name}: missing header")
    require(len(reader.fieldnames) == len(set(reader.fieldnames)), f"{name}: duplicate header")
    require(set(columns.split()) <= set(reader.fieldnames), f"{name}: missing required columns")
    rows = list(reader)
    require(allow_empty or rows, f"{name}: empty table")
    for row in rows:
        require(None not in row and all(v is not None for v in row.values()), f"{name}: malformed row")
    return rows

def audit(reports):
    checks, summary, candidates, symmetry, weight_issues = [], [], [], [], []
    def check(name, status, detail):
        checks.append({"Check": name, "Status": status, "Detail": detail})
        print(f"[{status}] {name}: {detail}", flush=True)

    check("Input reports", "PASS", f"{len(reports)} required reports present and readable")
    exports = {}
    for r in table(reports, FILES[0], "Pose Vertices Normals Faces UniqueEdges"):
        name = r["Pose"]
        require(name and name not in exports, f"Duplicate or empty export pose: {name}")
        counts = tuple(integer(r[k], k, 1) for k in ("Vertices", "Normals", "Faces", "UniqueEdges"))
        require(counts[0] == counts[1], f"{name}: vertices/normals mismatch")
        exports[name] = counts
    require("Rest" in exports, "Missing Rest export")
    require(all(v == exports["Rest"] for v in exports.values()), "Topology/export counts change between poses")
    vertices, _, faces, total_edges = exports["Rest"]
    check("Export count consistency", "PASS", f"{len(exports)} poses; {vertices} vertices, {faces} faces, {total_edges} unique edges")

    def edge_key(row):
        pose = row["Pose"]
        a, b = sorted(integer(row[k], k) for k in ("VertexA", "VertexB"))
        require(pose in exports and pose != "Rest", f"Unknown distorted pose: {pose}")
        require(a < b < vertices, f"{pose}: edge index outside mesh or degenerate")
        return pose, a, b

    edges = {}
    for row in table(reports, FILES[1], "Pose VertexA VertexB Ratio RestLength PoseLength", allow_empty=True):
        key = edge_key(row)
        require(key not in edges, f"Duplicate undirected edge: {key}")
        ratio = number(row["Ratio"], "Ratio")
        rest, posed = (number(row[k], k) for k in ("RestLength", "PoseLength"))
        require(rest > 0 and posed >= 0 and close(ratio, posed/rest), f"{key}: inconsistent lengths")
        require(ratio < LOW or ratio > HIGH, f"{key}: ratio inside configured interval")
        edges[key] = ratio
    edge_counts = collections.Counter(key[0] for key in edges)
    check("Baseline edge records", "PASS", f"{len(edges)} unique abnormal edges; ratios independently recomputed from reported lengths")

    trials = collections.defaultdict(dict)
    for r in table(reports, FILES[2], "Pose DeltaY DeltaZ BadEdges MinRatio MaxRatio SquaredStrain"):
        pose = r["Pose"]
        require(pose in exports and pose != "Rest", f"Unexpected trial pose: {pose}")
        y, z = (number(r[k], k) for k in ("DeltaY", "DeltaZ"))
        bad = integer(r["BadEdges"], "BadEdges")
        low, high, strain = (number(r[k], k) for k in ("MinRatio", "MaxRatio", "SquaredStrain"))
        require(0 <= low <= high and strain >= 0 and bad <= total_edges, f"{pose}: impossible trial metrics")
        require((bad == 0) == (low >= LOW and high <= HIGH), f"{pose}: extrema conflict with abnormal-edge count")
        lower_bound = max((low-1)**2, (high-1)**2)
        require(strain + 1e-8 >= lower_bound, f"{pose}: strain below extrema lower bound")
        require((y, z) not in trials[pose], f"{pose}: duplicate trial offset")
        trials[pose][(y,z)] = {"bad": bad, "low": low, "high": high, "strain": strain}
    selections = {}
    for line in reports[FILES[3]].decode("utf-8-sig").splitlines():
        if not line.strip():
            continue
        pose, sep, values = line.partition(":")
        require(sep and pose.strip() not in selections, f"Malformed or duplicate selection: {line}")
        offsets = values.split(",")
        require(len(offsets) == 2, f"Malformed offset selection: {line}")
        selections[pose.strip()] = tuple(number(v.strip(), "Selected offset") for v in offsets)
    require(set(trials) == set(selections) == set(exports)-{"Rest"}, "Trial, selection and pose coverage mismatch")
    before_total = after_total = 0
    for pose, grid in sorted(trials.items()):
        require((0.0,0.0) in grid, f"{pose}: no zero-offset baseline")
        require(len(grid) >= 2, f"{pose}: no comparison trial")
        base = grid[(0.0,0.0)]
        require(base["bad"] == edge_counts[pose], f"{pose}: baseline counts disagree between V30 and V31")
        if edge_counts[pose]:
            ratios = [v for k,v in edges.items() if k[0] == pose]
            if min(ratios) < LOW:
                require(close(min(ratios), base["low"]), f"{pose}: baseline minimum conflicts with edge report")
            if max(ratios) > HIGH:
                require(close(max(ratios), base["high"]), f"{pose}: baseline maximum conflicts with edge report")
        selected = selections[pose]
        require(selected in grid, f"{pose}: selected trial is missing")
        winner = grid[selected]
        require(close(winner["strain"], min(x["strain"] for x in grid.values())), f"{pose}: selection is not a minimum-strain trial")
        max_y = max(abs(p[0]) for p in grid)
        max_z = max(abs(p[1]) for p in grid)
        boundary = ((max_y > 0 and abs(selected[0]) == max_y) or
                    (max_z > 0 and abs(selected[1]) == max_z))
        for (y,z), r in sorted(grid.items(), key=lambda item:(item[1]["strain"], item[1]["bad"], item[0])):
            dominated = any(
                other["strain"] <= r["strain"] and other["bad"] <= r["bad"] and
                (other["strain"] < r["strain"] or other["bad"] < r["bad"])
                for other in grid.values()
            )
            candidates.append({"Pose":pose,"DeltaY":y,"DeltaZ":z,"BadEdges":r["bad"],
                "MinRatio":r["low"],"MaxRatio":r["high"],"SquaredStrain":r["strain"],
                "Selected":(y,z)==selected,"ParetoOptimal":not dominated,
                "NonRegression":r["bad"]<=base["bad"] and r["strain"]<=base["strain"]
                                 and r["low"]>=base["low"] and r["high"]<=base["high"]})
        before_total += base["bad"]
        after_total += winner["bad"]
        summary.append({"Pose":pose,"Trials":len(grid),"BaselineBadEdges":base["bad"],
            "SelectedBadEdges":winner["bad"],"BaselineStrain":base["strain"],
            "SelectedStrain":winner["strain"],"StrainImprovementPct":
            round(100*(base["strain"]-winner["strain"])/base["strain"],4) if base["strain"] else 0,
            "SelectedMinRatio":winner["low"],"SelectedMaxRatio":winner["high"],
            "SelectedDeltaY":selected[0],"SelectedDeltaZ":selected[1],
            "SearchBoundary":boundary,"QualityGate":"OPEN" if winner["bad"] else "INTERVAL_PASS"})
    check("Trial and selection consistency", "PASS", f"{len(candidates)} rows; {len(trials)} baselines and selections reconciled")
    check("Distortion quality gate", "OPEN" if after_total else "PASS",
          f"{before_total} -> {after_total} reported unique abnormal edges; interval [{LOW}, {HIGH}]")
    boundary_count = sum(r["SearchBoundary"] for r in summary)
    check("Search convergence", "OPEN" if boundary_count else "INFO",
          f"{boundary_count}/{len(summary)} selected trials lie on the sampled boundary; no convergence proof")

    # Compare named counterpart reports only; not a claim about physical symmetry.
    for pose in sorted(trials):
        if not pose.startswith("Left"):
            continue
        other = "Right" + pose[4:]
        if other not in trials:
            continue
        common = set(trials[pose]) & set(trials[other])
        for offset in sorted(common):
            a,b = trials[pose][offset], trials[other][offset]
            symmetry.append({"PoseA":pose,"PoseB":other,"DeltaY":offset[0],"DeltaZ":offset[1],
                "BadEdgeDifference":a["bad"]-b["bad"],
                "MinRatioDifference":a["low"]-b["low"],"MaxRatioDifference":a["high"]-b["high"],
                "StrainDifference":a["strain"]-b["strain"]})
    check("Counterpart comparison","INFO",f"{len(symmetry)} matched trials; equal offsets are not proof of mirrored transforms")

    bind = {}
    for r in table(reports, FILES[5], "Id IdentityError Status"):
        bone = integer(r["Id"], "BoneId")
        require(bone not in bind, f"Duplicate bind record {bone}")
        err = number(r["IdentityError"], "IdentityError")
        require(err >= 0, "Negative identity error")
        bind[bone] = err
    inverse_error = max(bind.values())
    check("Matrix inverse consistency","PASS" if inverse_error <= 1e-6 else "OPEN",
          f"{len(bind)} records; max identity error {inverse_error:.6g}")
    check("Original bind verification","OPEN","A mathematical inverse is not evidence of an original bind matrix")

    groups = collections.defaultdict(dict)
    for r in table(reports, FILES[6], "MeshOffset Vertex PaletteSlot BoneId WeightByte"):
        key = (integer(r["MeshOffset"], "MeshOffset"), integer(r["Vertex"], "Vertex"))
        slot,bone,weight = (integer(r[k], k) for k in ("PaletteSlot","BoneId","WeightByte"))
        require(bone in bind, f"Skin references unknown bone {bone}")
        require(weight <= 255 and weight > 0, f"{key}: invalid weight byte")
        require(slot not in groups[key], f"{key}: duplicate palette slot")
        groups[key][slot] = weight
    for key, weights in groups.items():
        total = sum(weights.values())
        if total != 255:
            weight_issues.append({"MeshOffset":key[0],"Vertex":key[1],"WeightSum":total})
    require(len(groups)==vertices, f"Skin group count {len(groups)} differs from export vertex count {vertices}")
    check("Skin weight totals","PASS" if not weight_issues else "OPEN",
          f"{len(groups)} vertex groups; {len(weight_issues)} non-255 totals")

    attributed = collections.defaultdict(dict)
    for r in table(reports, FILES[4], "Pose VertexA VertexB Ratio Vertex BoneId Weight", allow_empty=True):
        key = edge_key(r)
        require(key in edges and close(number(r["Ratio"],"Ratio"),edges[key]), f"Attribution refers to missing or inconsistent edge {key}")
        vertex, bone = (integer(r[k], k) for k in ("Vertex","BoneId"))
        require(vertex in key[1:] and bone in bind, f"{key}: invalid attributed vertex/bone")
        w = number(r["Weight"],"Weight")
        require(0 < w <= 1 and bone not in attributed[(key,vertex)],f"{key}: invalid or duplicate attributed weight")
        attributed[(key,vertex)][bone] = w
    expected = {(key, vertex) for key in edges for vertex in key[1:]}
    require(set(attributed)==expected,"Attribution missing or extra edge endpoints")
    bad_weights = sum(not close(sum(w.values()),1,1e-6) for w in attributed.values())
    check("Edge attribution coverage","PASS" if not bad_weights else "OPEN",
          f"{len(attributed)} edge endpoints; {bad_weights} non-unit weight totals")

    textures = {}
    for r in table(reports, FILES[8], "Header Width Height Size Preview"):
        name = Path(r["Preview"]).stem
        if name.endswith("_BGRA_candidate"):
            name = name[:-len("_BGRA_candidate")]
        require(name and name not in textures, "Missing or duplicate texture preview name")
        require(all(integer(r[k],k,1)>0 for k in ("Width","Height","Size")), "Invalid texture dimensions/size")
        textures[name] = r
    roundtrip = {}
    for r in table(reports, FILES[7], "Texture DDSMatchesSource GSMatchesResizedPNG OriginalColorVerified HardwareVerified"):
        name = r["Texture"]
        if name.endswith("_BGRA_candidate"):
            name = name[:-len("_BGRA_candidate")]
        require(name and name not in roundtrip, "Duplicate texture roundtrip record")
        roundtrip[name] = [flag(r[k]) for k in ("DDSMatchesSource","GSMatchesResizedPNG","OriginalColorVerified","HardwareVerified")]
    require(set(textures)==set(roundtrip), f"Texture roundtrip coverage differs: {sorted(set(textures)^set(roundtrip))}")
    dds,gs,color,hardware = [sum(v[i] for v in roundtrip.values()) for i in range(4)]
    n = len(roundtrip)
    check("Texture roundtrip report","PASS" if dds==gs==n else "OPEN",
          f"DDS {dds}/{n}; GS {gs}/{n} reported matches (not recomputed from image bytes)")
    check("Original texture color evidence","PASS" if color==n else "OPEN",f"{color}/{n} reported verified")
    check("Hardware evidence","PASS" if hardware==n else "OPEN",f"{hardware}/{n} texture entries reported hardware verified; not a game boot test")
    check("Runtime/engine verification","OPEN","No executable runtime or hardware boot test is part of this report audit")

    totals = {"baseline_bad_edges":before_total,"selected_bad_edges":after_total,
              "improvement_pct":round(100*(before_total-after_total)/before_total,4) if before_total else 0,
              "trials":len(candidates),"reports_read":len(reports),
              "open_checks":sum(r["Status"]=="OPEN" for r in checks)}
    return checks,summary,candidates,symmetry,weight_issues,totals

def csv_bytes(rows, columns=None):
    if columns is None:
        columns = list(rows[0]) if rows else []
    output = io.StringIO(newline="")
    writer = csv.DictWriter(output,fieldnames=columns)
    writer.writeheader()
    writer.writerows(rows)
    return output.getvalue().encode("utf-8-sig")

def save(source,reports,result):
    checks,summary,candidates,symmetry,weight_issues,totals = result
    stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    output_dir = source.parent
    out = output_dir / f"V32_Diagnostics_{stamp}.zip"
    report = [
        f"{BUILD} REPORT AUDIT", "Evidence validation completed; quality gates may remain OPEN.",
        "All measurements refer to supplied diagnostic reports, not a fresh geometry or hardware test.",
        f"Bad edges: {totals['baseline_bad_edges']} -> {totals['selected_bad_edges']} ({totals['improvement_pct']:.2f}% fewer)",
        "", "CHECKLIST",
    ] + [f"[{r['Status']}] {r['Check']}: {r['Detail']}" for r in checks]
    report += ["", "PASS = report-level consistency, not asset or engine certification.",
        "OPEN = unresolved quality or verification requirement.",
        "INFO = diagnostic comparison, not a pass/fail.",
        "A boundary winner has not established convergence. Do not apply a reported offset automatically.",
        "Input was read-only; no models, textures or executable game are produced."]
    manifest = {"build":BUILD,"totals":totals,"inputs":{
        name:{"bytes":len(data),"sha256":hashlib.sha256(data).hexdigest()} for name,data in reports.items()}}
    payload = {
        "V32_Status.txt":("\n".join(report)+"\n").encode("utf-8"),
        "V32_Checklist.csv":csv_bytes(checks),
        "V32_Pose_Summary.csv":csv_bytes(summary),
        "V32_Ranked_Trials.csv":csv_bytes(candidates),
        "V32_Counterpart_Comparison.csv":csv_bytes(symmetry,["PoseA","PoseB","DeltaY","DeltaZ","BadEdgeDifference","MinRatioDifference","MaxRatioDifference","StrainDifference"]),
        "V32_Weight_Issues.csv":csv_bytes(weight_issues,["MeshOffset","Vertex","WeightSum"]),
        "V32_Manifest.json":json.dumps(manifest,indent=2,allow_nan=False).encode("utf-8"),
    }
    fd,tmp = tempfile.mkstemp(prefix=".v32_",suffix=".tmp",dir=output_dir)
    os.close(fd)
    try:
        with zipfile.ZipFile(tmp,"w",compression=zipfile.ZIP_DEFLATED) as archive:
            for name,data in payload.items():
                archive.writestr(name,data)
        require(os.path.getsize(tmp)<OUTPUT_LIMIT,"Output exceeds 500 MB")
        with zipfile.ZipFile(tmp) as archive:
            require(archive.testzip() is None and set(archive.namelist())==set(payload),"Output archive verification failed")
        require(not out.exists(),"Output path already exists")
        os.replace(tmp,out)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return out,totals

def choose_source():
    supplied = os.environ.get("V32_INPUT","").strip().strip('"')
    if supplied:
        return Path(supplied).expanduser().resolve()
    batch = Path(os.environ["V32_SCRIPT"]).resolve()
    home=Path.home()
    folders = [batch.parent,home/"Desktop",home/"Downloads"]
    for key in ("OneDrive","OneDriveConsumer","OneDriveCommercial"):
        if os.environ.get(key):
            folders.append(Path(os.environ[key])/"Desktop")
    found=set()
    for folder in folders:
        if not folder.is_dir():
            continue
        for pattern in ("V31_Diagnostics.zip","FFXIII_V31_*/V31_Diagnostics.zip"):
            found.update(p.resolve() for p in folder.glob(pattern) if p.is_file())
    if found:
        newest=max(found,key=lambda p:p.stat().st_mtime)
        print(f"Found: {newest}")
        entered=input("Press ENTER to audit this ZIP, or paste a different ZIP/folder path: ").strip().strip('"')
        return Path(entered).expanduser().resolve() if entered else newest
    entered=input("Paste the path of V31_Diagnostics.zip or its report folder: ").strip().strip('"')
    require(entered,"No input selected")
    return Path(entered).expanduser().resolve()

def main():
    source=choose_source()
    require(source.exists(),f"Input not found: {source}")
    require(source.is_dir() or source.suffix.lower()==".zip","Input must be a ZIP or report directory")
    print(f"Reading: {source}",flush=True)
    reports=read_reports(source)
    result=audit(reports)
    out,totals=save(source,reports,result)
    print(f"\n[PASS] Verified output ZIP: {out} ({out.stat().st_size:,} bytes)")
    print(f"[INFO] {totals['open_checks']} unresolved quality checks; review V32_Status.txt.")
    print("Audit complete. Exit 0 means the audit ran, not that the model or hardware is verified.")
    return 0

if __name__=="__main__":
    try:
        sys.exit(main())
    except (EvidenceError,OSError,zipfile.BadZipFile,RuntimeError,UnicodeError,csv.Error,ValueError,EOFError) as exc:
        print(f"\n[ERROR] V32 stopped: {exc}",file=sys.stderr)
        print("No successful output archive was created. Original files are unchanged.",file=sys.stderr)
        sys.exit(2)
