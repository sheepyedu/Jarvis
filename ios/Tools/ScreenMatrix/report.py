"""Compare fixture assertions with rendered, localized anchor regions. Never count unverified frames."""
import argparse, json, unicodedata, collections, hashlib
from pathlib import Path

def norm(text):
    return ''.join(c for c in unicodedata.normalize('NFKC',text).lower() if c.isalnum())
def light_components(image):
    # Distinguish a small switch thumb from a bright panel. Preserve the measured
    # bounding box for manual follow-up instead of hiding the probe hit.
    points={(i%96,i//96) for i,v in enumerate(image) if v>195}
    components=[]
    while points:
        queue=[points.pop()]; part=[]
        while queue:
            x,y=queue.pop()
            part.append((x,y))
            for nxt in ((x,y-1),(x,y+1),(x-1,y),(x+1,y)):
                if nxt in points:
                    points.remove(nxt)
                    queue.append(nxt)
        if len(part)>5:
            xs,ys=zip(*part)
            components.append([min(xs),min(ys),max(xs),max(ys),len(part)])
    return sorted(components)

def evaluate(raw,out,partial=False):
    matrix=[json.loads(line) for line in (out/'plan.jsonl').read_text().splitlines()]
    seen=set(); visual={}; pixels={}; rows=[]
    for plan in matrix:
        key=plan['id']; p=raw/(key+'.ocr')
        if not p.exists():
            if partial:continue
            raise ValueError('Missing frame '+key)
        assert key not in seen
        seen.add(key)
        info=json.loads((raw/(key+'.json')).read_text())
        assert info['sha256']==hashlib.sha256((raw/(key+'.png')).read_bytes()).hexdigest()
        scene=json.loads(p.read_text())
        observed=info['observed']
        errors=[]
        for k,v in plan['expected'].items():
            if v!=observed.get(k):errors.append('state.'+k)
        # Only a root page owns a visible tab bar. Sheets and onboarding have
        # independent presentation roots, so never infer bar state from their OCR.
        root=(observed['onboarding']=='-' and observed['panel']=='-' and
              not plan['route'].startswith(('editor-', 'alert-')))
        if root:
            titles=['Jarvis','Work']+(['记忆','设置'] if plan['locale']=='zh' else ['Memory','Settings'])
            expectedTab = ('work' if plan['route'] in ('work-list','tour-work','tour-gate') else
                           'memory' if plan['route'] in ('memory-overview','tour-memory','memory-search','memory-projects') else
                           'settings' if plan['route'] in ('settings','tour-settings') else 'jarvis')
            expectedTitle=dict(zip(('jarvis','work','memory','settings'),titles))[expectedTab]
            plan['expected'].update(nativeBar='UITabBar',barTitles='|'.join(titles),barSelection=expectedTitle)
            for name in ['nativeBar','barTitles','barSelection']:
                if observed.get(name)!=plan['expected'][name]:errors.append('state.'+name)
            if int(observed.get('barHeight',0))<44:errors.append('native-tab-bar-size')
        if (scene['width'],scene['height'])!=(1206,2622):errors.append('dimensions')
        emptyChooser=plan['route']=='panel-hosts-empty'
        # Only two text controls exist in an empty chooser. Require both of them below.
        if scene['deviation']<7 or len(scene['regions'])<(2 if emptyChooser else 3):errors.append('blank-or-sparse')
        if (scene['mean']<112 if plan['scheme']=='light' else scene['mean']>164):errors.append('appearance')
        current=(raw/(key+'.gray')).read_bytes()
        components=[]
        if plan['scheme']=='dark':
            components=light_components(current)
            # A stock switch has a roughly 34 × 25 pt thumb. Require the sole bright
            # component to be thumb-sized, at the right edge and on a switch screen.
            control=plan['route'] in ('tour-library','editor-todo') and len(components)==1 and all(
                68<=left<right<=93 and right-left<10 and bottom-top<8 and area<=60
                for left,top,right,bottom,area in components)
            if scene['brightBlocks']>0 and not control:errors.append('bright-surface')
            if scene['lightPermille']>28:errors.append('large-light-area')
            if max(scene['bandMeans'])>132:errors.append('light-content-band')
        matched=[]
        edges=[]
        for region in scene['regions']:
            x1,y1,x2,y2=region['box']
            if not (6<=x1<x2<=994 and 58<=y1<y2<=985):
                edges.append(region)
                continue
            for target in plan['landmarks']:
                if norm(target) in norm(region['text']):
                    matched.append(dict(expected=target,**region))
                    break
        if not matched:errors.append('landmark-not-found-inside-safe-bounds')
        if emptyChooser and len({match['expected'] for match in matched})!=2:errors.append('missing-host-title-or-action')
        if plan['route']=='memory-search':
            # Both the query and its matching card should be visible, not the overview grid.
            if len([r for r in scene['regions'] if 'jarvismobile' in norm(r['text'])]) < 2:
                errors.append('missing-query-or-matching-card')
            if any(norm(t) in norm(r['text']) for r in scene['regions'] for t in ('最近更新','Recently updated')):
                errors.append('search-shows-overview')
        fingerprint=scene['content_sha256']
        if fingerprint in visual:errors.append('same-as-'+visual[fingerprint])
        else:visual[fingerprint]=key
        # Compare downsampled content with status and gesture bars removed, ignoring small color drift.
        for prior,(mean,reference) in pixels.items():
            if abs(mean-scene['mean'])>5:continue
            changed=0
            for a,b in zip(current,reference):
                if abs(a-b)>18: changed+=1
                if changed>len(current)*0.009:break
            else:
                errors.append('near-duplicate-of-'+prior)
                break
        if not errors:pixels[key]=(scene['mean'],current)
        file='frames/'+key+'.jpg'
        digest=hashlib.sha256((out/file).read_bytes()).hexdigest()
        rows.append(dict(**plan,observed=observed,assertions=dict(landmarks=matched,edgeCandidates=edges,
                         OCRRegions=len(scene['regions']),luma=scene['mean'],deviation=scene['deviation'],
                         brightestBlock=scene['brightestBlock'],brightBlocks=scene['brightBlocks'],lightComponents=components,
                         lightPermille=scene['lightPermille'],bandMeans=scene['bandMeans']),
                         width=scene['width'],height=scene['height'],status='CHECK' if errors else 'PASS',
                         issues=errors,evidence=file,simulator=info['udid'],pid=info['pid'],
                         png_sha256=info['sha256'],content_sha256=fingerprint,jpeg_sha256=digest))
    dest='partial' if partial else 'cases'
    (out/(dest+'.jsonl')).write_text(''.join(json.dumps(entry,ensure_ascii=False)+'\n' for entry in rows))
    good=[entry for entry in rows if not entry['issues']]
    summary=dict(planned=len(matrix),verified=len(good),flagged=len(rows)-len(good),rendered=len(rows))
    for attr in ('size','scheme','route','locale'):
        summary[attr]=dict(collections.Counter(row[attr] for row in good))
    roots=[row for row in rows if row['expected'].get('nativeBar')=='UITabBar']
    summary['nativeTabBar']={
        'checked':len(roots), 'failed':[item['id'] for item in roots if item['issues']],
        'selected':dict(collections.Counter(row['observed'].get('barSelection','-') for row in roots))}
    dark=[row for row in rows if row['scheme']=='dark']
    if dark:
        summary['darkAudit']={
            'checked':len(dark),
            'failed':[row['id'] for row in dark if row['issues']],
            'brightControlReview':[row['id'] for row in dark if row['assertions']['brightBlocks']],
            'maxLuma':max(row['assertions']['luma'] for row in dark),
            'maxBandMean':max(max(row['assertions']['bandMeans']) for row in dark),
            'maxLightPermille':max(row['assertions']['lightPermille'] for row in dark)}
    print('rendered',len(rows),'verified',len(good),'flagged',len(rows)-len(good))
    for item in rows:
        if item['issues']: print(item['id'],item['route'],item['issues'])
    if not partial:
        (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n')
        assert len(good)==len(matrix), 'One or more screens still need review'
    return rows

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('scratch',type=Path); ap.add_argument('output',type=Path);ap.add_argument('--partial',action='store_true')
    args=ap.parse_args()
    evaluate(args.scratch/'frames',args.output,args.partial)
