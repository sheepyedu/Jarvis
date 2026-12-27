#!/usr/bin/env python3
"""Single-simulator regression suite with independent process retries for flagged states."""
import argparse, json, os, shutil, subprocess, sys, tempfile
from pathlib import Path
from report import evaluate

TOOLS=Path(__file__).resolve().parent
IOS=TOOLS.parents[1]
PYTHON=sys.executable

def archive(out, rows, label, selected):
    location=out/label
    location.mkdir(exist_ok=True)
    with (location/'cases.jsonl').open('w') as f:
        for row in rows:
            if row['id'] not in selected: continue
            jpg=out/row['evidence']
            shutil.copyfile(jpg,location/jpg.name)
            f.write(json.dumps(dict(row,evidence=jpg.name),ensure_ascii=False)+'\n')

def run(out, filename, *args):
    with (out/filename).open('w') as log:
        subprocess.run(list(map(str,args)),stdout=log,stderr=subprocess.STDOUT,check=True)

def capture(device,build,out,selected=(),label='capture',isolated=False):
    args=[PYTHON,TOOLS/'capture.py',device,build,out]
    if selected:args+=['--only',*selected]
    if isolated:args+=['--batch-size','1']
    run(out,label+'.log',*args)
    n=len((out/'plan.jsonl').read_text().splitlines())
    run(out,label+'-ocr.log',build/'OCR',build/'frames',out/'frames',n)
    return evaluate(build/'frames',out,partial=True)

def finish(build,out):
    rows=evaluate(build/'frames',out)
    run(out,'sheets.log',PYTHON,TOOLS/'sheets.py',build,out)
    with (out/'frames.sha256').open('w') as f:
        for row in rows:print(row['jpeg_sha256'],row['evidence'],sep='  ',file=f)
    (out/'partial.jsonl').unlink(missing_ok=True)

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('udid', help='Dedicated iPhone 18 Pro simulator named Jarvis-iOS-Dev72')
    parser.add_argument('out',type=Path,help='Fresh output directory')
    args=parser.parse_args()
    os.environ.setdefault('DEVELOPER_DIR','/Applications/Xcode.app/Contents/Developer')
    out=args.out.resolve()
    out.mkdir(parents=True,exist_ok=False)
    (out/'frames').mkdir()
    with tempfile.TemporaryDirectory(prefix='.screenmatrix-',dir=IOS) as tmp:
        build=Path(tmp)
        run(out,'build.log',PYTHON,TOOLS/'build.py',build)
        run(out,'vision-build.log','xcrun','swiftc','-O',TOOLS/'OCR.swift','-o',build/'OCR')
        rows=capture(args.udid,build,out)
        flags=[row['id'] for row in rows if row['issues']]
        if flags:
            archive(out,rows,'initial',flags)
            capture(args.udid,build,out,flags,label='isolated',isolated=True)
        finish(build,out)

if __name__=='__main__': main()
