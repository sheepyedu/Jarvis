"""Contact sheets using the repo's native Core Graphics renderer and the original simulator screenshots."""
from pathlib import Path
import csv, json, shutil, subprocess, sys
tools = Path(__file__).resolve().parent
raw = Path(sys.argv[1]).resolve()/'frames'
out = Path(sys.argv[2]).resolve()
directory = raw.parent/'contact'
directory.mkdir(exist_ok=True)
selected = [1,2,4,7,13,15,17,22,27,31,39,53,61,63,66,98,128,144,147,158]
if (raw/'IPH-176.png').exists():
    selected += [161,162,163,164,165,166,167,168,173,175]
if (raw/'IPH-178.png').exists():
    selected += [14,21,24,28,82,89,92,96,177,178]
if len(sys.argv)>3: selected = [int(v) for v in sys.argv[3:]]
with (directory/'captures.tsv').open('w') as handle:
    writer=csv.writer(handle,delimiter='\t',lineterminator='\n')
    writer.writerow(('file','route','appearance','locale','pid','udid'))
    for i in selected:
        key=f'IPH-{i:03d}'
        row=json.loads((raw/(key+'.json')).read_text())
        png=key+'.png'
        if not (directory/png).is_symlink(): (directory/png).symlink_to(raw/png)
        writer.writerow([png,f"{i:03d} {row['route'][:13]} {row['size']}",row['scheme'],row['locale'],row['pid'],row['udid']])
subprocess.run(['xcrun','swift',str(tools.parent/'VerifyScreens.swift'),str(directory),'--partial'],check=True)
for i in range((len(selected)+9)//10):
    name=f'review-{i+1:02d}.jpg'
    shutil.copyfile(directory/name,out/name)
