"""Render state fixtures on one dedicated simulator. No gesture, tap or text injection."""
from pathlib import Path
import argparse, hashlib, json, os, subprocess, time, uuid
# route | exact state | expected Chinese visual landmarks | expected English landmarks
# Landmarks separated by / are alternatives for the same screen region.
cases = """onboarding-welcome|onboarding:0|连接我的/随身同行/先体验演示|Connect my Mac/Try a demo/on the go
onboarding-pair|onboarding:1|局域网备用连接/远程中继|Local network fallback/Remote relay
onboarding-ready|onboarding:2|演示已就绪/随用随学/跳过指引|Demo ready/Show tips as I go/Skip tips
tour-home|tour:0|聊聊/推荐问题/下一步|Chat with Jarvis/below the message field
tour-voice|tour:1|随时开口/手掌/输入框为空|Start talking/tap the hand/chat is idle
tour-work|tour:5|把工作交给/智能体/遇到提问|Start Work/Choose an agent/approvals here
tour-gate|tour:8|优先处理/需要回复/先看上下文|Review requests first/Filter by/Before granting
tour-memory|tour:6|管理五类/输入关键词/返回总览|Manage memory/Browse by category/return to the overview
tour-todo|tour:2|记下一件事/小旗/回车|Add a to-do/Flag a priority/press Return
tour-review|tour:3|回看一天/切换日期/周报|Review your day/Pick a date/and reports
tour-dream|tour:4|整理记忆/授权的活动/采纳建议|Start Dreaming/recent activity/You decide
tour-settings|tour:7|管理连接/切换电脑/指引回放|Manage connections/Switch Mac/replay the tour
tour-library|panel:lessons|新手指引/首次进入/学习进度|First-use tips/Show tips/Turning tips
home-aurora|desk:chat|今天聊点/本机演示/今天有哪些事|on your mind/Local demo/my attention
home-chat|desk:chat|操作编号/重复请求/高风险操作/断网后|operation ID/duplicate sends/original receipt/risky actions
home-voice-listening|panel:voice|聆听中/良好|Listening/Good
home-voice-high-latency|panel:voice|高延迟/网络较慢/等待电脑回复|Slow network/Waiting for Mac/Slow
home-todos|desk:tasks|未完成/今天与逾期/采纳完成/发布清单|Due & overdue/Mark done/mobile release/possible completion
home-review|desk:review|活动分布/今日复盘/本周回顾|Activity/Daily report/Weekly report
home-dream|desk:dream|最近一次整理/立即触发整理/请你确认|Latest digest/Start Dreaming/For your review
work-list|tab:work|弱网下的/发起/运行中/待确认|Verify sync recovery/New Work/Needs input
work-detail|panel:work|允许写入/回归测试/弱网下的/补充引导|Verify sync recovery/regression tests/Your decision
work-launch|panel:launch|权限与记忆/启动演示任务/希望智能体|Access & memory/Start demo task/New Work
memory-overview|tab:memory|搜索记忆/人物/最近更新|Search memory/People/Recently updated
memory-people|panel:people|人物关系/交互设计/朋友|People map/Product designer/Friends
memory-search|tab:memory|Jarvis Mobile/语音体验|Jarvis Mobile/Test voice
memory-projects|tab:memory|城市声音档案/春季展览/雨夜|City sound archive/Spring exhibition/Record a rainy evening
settings|tab:settings|重看新手指引/发件箱与诊断/切换或配对/退出演示|Outbox & diagnostics/Replay first-use/Exit demo
guides|panel:guides|操作指南/用二维码/弱网/一键部署|Operational guides/Pair by QR/Offline queue/Deploy over SSH
weak-network-banner|pending:2|弱网重连中/待同步|Reconnecting/queued
sync-conflict|conflicts:1|解决同步冲突/采用电脑版本/保留手机修改|Resolve sync conflict/Keep iPhone changes/Use Mac version
outbox-held|held:1|确认延迟操作/现在还要执行/丢弃草稿|Confirm delayed action/Still want to run/Discard draft
diagnostics|panel:diagnostics|重新同步/同步游标/发件箱与诊断|Sync again/Sync cursor/Outbox & diagnostics
connection|panel:connection|局域网备用连接/远程中继|Local network fallback/relay in your Mac"""
def plan():
    result=[]
    for size,lang,style in [('L','zh','light'),('L','en','dark'),('L','zh','dark'),('L','en','light'),
                            ('XL','zh','light'),('S','en','dark')]:
        for i,line in enumerate(cases.splitlines()):
            route,state,zh,en=line.split('|')
            if size!='L' and route not in ('home-todos','tour-home','tour-gate','home-review','onboarding-ready',
                  'work-launch','settings','sync-conflict','memory-overview','outbox-held','tour-library','work-detail'):
                continue
            k,v=state.split(':')
            expected={k:v, 'demo':'true', 'route':route, 'locale':lang, 'scheme':style, 'size':size}
            if route=='sync-conflict': expected['panel']='conflict'
            if route=='outbox-held': expected['panel']='held'
            result.append(dict(id=f'IPH-{len(result)+1:03d}',route=route,locale=lang,scheme=style,size=size,
                               expected=expected,landmarks=(zh if lang=='zh' else en).split('/')))
    extra="""panel-history|panel:history|聊天历史/搜索对话|Chat history/Search conversations
panel-hosts|panel:hosts|Studio Mac/Travel Mac|Studio Mac/Travel Mac
panel-pair|panel:pairing|粘贴配对码/局域网备用连接|Paste pairing link/Local network fallback
panel-confirm|invitation:true|确认并连接/身份指纹/中继令牌|Trust and connect/Relay token/identity fingerprint
editor-memory|tab:memory|编辑记忆/保存记忆/补充信息|Edit memory/Save memory/Details
editor-new-memory|tab:memory|新建记忆/内容/标题|New memory/Title/Notes
editor-todo|desk:tasks|编辑待办/设置截止时间|Edit to-do/Due date
alert-push|push:true|任务已完成/回归测试全部|Work complete/regression tests passed"""
    for lang in ("zh","en"):
        for line in extra.splitlines():
            route,state,zh,en=line.split("|")
            k,v=state.split(":")
            expected={k:v,'demo':'true','route':route,'locale':lang,'scheme':'dark','size':'L'}
            result.append(dict(id=f'IPH-{len(result)+1:03d}',route=route,locale=lang,scheme='dark',size='L',
                               expected=expected,landmarks=(zh if lang=='zh' else en).split('/')))
    for lang in ("zh","en"):
        route = "panel-hosts-empty"
        expected={'panel':'hosts','demo':'true','route':route,'locale':lang,'scheme':'dark','size':'L'}
        result.append(dict(id=f'IPH-{len(result)+1:03d}',route=route,locale=lang,scheme='dark',size='L',
                           expected=expected,landmarks=(["切换Mac","配对"] if lang=="zh" else ["Switch Mac","Pair another Mac"])))
    return result
if __name__=='__main__':
    args=argparse.ArgumentParser()
    args.add_argument('udid'); args.add_argument('build', type=Path); args.add_argument('out', type=Path)
    args.add_argument('--only',nargs='+'); args.add_argument('--batch-size',type=int,default=34)
    opt=args.parse_args()
    device=opt.udid
    out=opt.out.resolve()
    scratch=opt.build.resolve()
    raw=scratch/'frames'; raw.mkdir(parents=True,exist_ok=True)
    out.mkdir(parents=True,exist_ok=True)
    os.environ.setdefault("DEVELOPER_DIR","/Applications/Xcode.app/Contents/Developer")
    def sim(*args):
        return subprocess.check_output(['xcrun','simctl',*args],text=True,stderr=subprocess.PIPE,timeout=100).strip()
    phones=[d for runtime,rows in json.loads(sim('list','devices','available','-j'))['devices'].items()
            for d in rows if d['udid']==device and d['name']=='Jarvis-iOS-Dev72' and '.iOS-' in runtime]
    assert len(phones)==1,'Explicit Jarvis-iOS-Dev72 simulator UDID required'
    bundle='local.jarvis.mobile.matrix72'
    matrix=plan()
    (out/'plan.jsonl').write_text(''.join(json.dumps(x,ensure_ascii=False)+'\n' for x in matrix))
    if opt.only: matrix=[r for r in matrix if r['id'] in opt.only]
    assert matrix
    try:
        sim('bootstatus',device,'-b')
        sim('install',device,str(scratch/'derived/Build/Products/Debug-iphonesimulator/JarvisMobile.app'))
        docs=Path(sim('get_app_container',device,bundle,'data'))/'Documents'
        for offset in range(0,len(matrix),opt.batch_size):
            group=matrix[offset:offset+opt.batch_size]
            # Alternate panels. Reopening the same sheet during dismissal can retain its old @State.
            if len(group)==34: group=group[::2]+group[1::2]
            batch=uuid.uuid4().hex
            process=sim('launch','--terminate-running-process',device,bundle,'--matrix',batch,
                    *['_'.join([x[k] for k in ('id','route','locale','scheme','size')]) for x in group])
            pid=int(process.split(':')[-1])
            ready=docs/(batch+'-ready')
            captured=docs/(batch+'-captured')
            for case in group:
                key=case['id']
                limit=time.monotonic()+35
                while time.monotonic()<limit:
                    os.kill(pid,0)
                    if ready.exists():
                        actual=json.loads(ready.read_bytes())
                        if actual['id']==key: break
                    time.sleep(.05)
                else: raise RuntimeError('Fixture timed out '+key)
                png=raw/(key+'.png')
                sim('io',device,'screenshot','--type=png',str(png))
                os.kill(pid,0)
                assert png.stat().st_size>40000
                assert json.loads(ready.read_bytes())==actual
                captured.write_text(key)
                case.update(observed=actual,pid=pid,udid=device,sha256=hashlib.sha256(png.read_bytes()).hexdigest())
                (raw/(key+'.json')).write_text(json.dumps(case,ensure_ascii=False))
                print(key,case['route'],case['locale'],case['scheme'],case['size'],png.stat().st_size,flush=True)
    finally:
        try: sim('terminate',device,bundle)
        except subprocess.CalledProcessError: pass
        sim('shutdown',device)
