"""Regenerate the repository progress graphic from verified README tasks."""
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
readme = (root / "README.md").read_text(encoding="utf-8")
rows = []
for key, label in (("desktop", "Desktop preview"), ("hardware", "Real PS2 hardware")):
    block = readme.split(f"<!-- {key} -->")[1].split(f"<!-- end {key} -->")[0]
    items = re.findall(r"^- \[([ xX])\] ", block, re.M)
    if not items:
        raise ValueError(f"No checklist for {key}")
    rows.append((label, len(items)-items.count(" "), len(items)))

done = sum(r[1] for r in rows)
total = sum(r[2] for r in rows)
svg = ['<svg xmlns="http://www.w3.org/2000/svg" width="800" height="218" viewBox="0 0 800 218" role="img">',
       f'<title>{done} of {total} milestones verified</title>',
       '<rect width="800" height="218" rx="14" fill="#101d32"/>',
       '<g font-family="DejaVu Sans, sans-serif" fill="#eff6ff">',
       f'<text x="26" y="36" font-weight="bold" font-size="21">{done} of {total} milestones verified</text>']
for index, (label, complete, count) in enumerate(rows):
    y = 81 + index*76
    svg.append(f'<text x="26" y="{y}" font-size="19">{label}</text>')
    svg.append(f'<text x="774" y="{y}" text-anchor="end" font-size="19">{complete} / {count}</text>')
    step = 754/count
    for i in range(count):
        color = "#42dfbc" if i < complete else "#455b77"
        svg.append(f'<rect x="{26+i*step:.2f}" y="{y+12}" width="{step-6:.2f}" height="20" rx="5" fill="{color}"/>')
svg.append("</g></svg>")
(root / "progress.svg").write_bytes(("\n".join(svg)+"\n").encode())
