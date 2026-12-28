"""Assemble a self-contained review ledger from the checked-in change notes.

From windows/, run python3 tools/parity-report.py --output /path/ledger.
No machine names, environment values or user profiles are collected.
"""
import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "docs" / "parity"
AREAS = {
    "home": "首页与光带", "connectors": "连接器", "settings": "设置与系统",
    "memory": "记忆", "daily": "待办、复盘与整理", "commands": "命令与工具",
    "chat": "聊天与 Work", "details": "跨页协作与安全", "system": "执行与恢复",
    "privacy": "数据可见性", "shell": "布局与动效",
}
# Some rows describe two parts of the same fix (entry points or layers).
# Keep the evidence for each part but count them as a single change.
RELATED = {
    "home": [(5,7), (11,13), (12,14), (17,18), (21,22), (24,25), (32,42), (30,31)],
    "memory": [(2,3), (6,7), (15,16), (25,26), (31,32), (33,34)],
    "connectors": [(1,2), (4,5), (7,8,9), (15,16), (17,18), (22,23)],
    "settings": [(1,4), (2,3), (6,7), (8,9), (14,15), (16,17), (18,19), (22,23)],
    "daily": [(2,3), (11,12), (15,16), (21,22), (26,27), (31,32,33,34), (40,41)],
    "chat": [(2,3), (4,5,6), (7,8), (13,14), (15,16), (20,21)],
    "commands": [(4,5,6), (10,11), (12,13), (15,16), (18,20)],
    "details": [(1,2), (3,4), (12,13), (14,15,18)],
    "system": [(1,2)], "privacy": [(1,2), (3,4)], "shell": [(1,3)],
}
# Shared issues involving more than one file/entry point.
CROSS = {
    "commands:1":"home:34","commands:2":"home:35","commands:3":"home:32",
    "chat:9":"home:21","chat:24":"home:32",
    "system:5":"commands:8","privacy:3":"daily:31",
    "shell:7":"commands:17","details:7":"chat:23",
}

def collect():
    raw = {}
    joined = dict(CROSS)
    for area in AREAS:
        data = json.loads((SOURCES / (area+".json")).read_text(encoding="utf-8"))
        for n,record in enumerate(data,1):
            assert len(record)==4 and all(isinstance(v,str) and v for v in record)
            source = ROOT / record[2].split("#")[0]
            assert source.is_file(),source
            raw[f"{area}:{n}"]=record
        for first,*rest in RELATED[area]:
            for index in rest:
                joined[f"{area}:{index}"]=f"{area}:{first}"
    assert all(k in raw and v in raw for k,v in joined.items())
    result={}
    for key,record in raw.items():
        target=key
        while target in joined:
            target=joined[target]
        result.setdefault(target,[]).append(record)
    table=[]
    for key,items in result.items():
        cols=[" ／ ".join(dict.fromkeys(i[c] for i in items)) for c in range(4)]
        table.append([AREAS[key.split(':')[0]],*cols])
    return table

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output',type=Path,required=True)
    out=parser.parse_args().output
    out.mkdir(parents=True,exist_ok=True)
    rows=collect()
    lines=['# Jarvis Windows R9 对照清单','',
           f'合并同一问题的不同入口和实现层后保留 {len(rows)} 项。上一轮 Windows 候选版为比较起点，Mac 行为以同仓 SwiftUI 源码和离屏渲染为参照。每项对应一组变更，有些属于 Windows 适配或本轮复查时发现的新问题。','',
           '“依据”是复查路径。套件名表示相关回归范围，不代表每一处细节都由该套件独立断言。代码复核、第三方账号和真机待验会单独标注。','',
           '| 编号 | 模块 | 原有差异 | 已改行为 | 位置 | 依据与边界 |','|---|---|---|---|---|---|']
    for i,row in enumerate(rows,1):
        lines.append('| %03d | '%i+' | '.join(c.replace('|','&#124;').replace('\n',' ') for c in row)+' |')
    (out/'逐项差异清单.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    (out/'changes.json').write_text(json.dumps(rows,ensure_ascii=False,indent=1),encoding='utf-8')
    print(len(rows), {k:sum(v[0]==k for v in rows) for k in AREAS.values()})

if __name__=='__main__':
    main()
