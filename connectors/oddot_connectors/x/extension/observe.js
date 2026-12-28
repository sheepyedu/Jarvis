(() => {
  'use strict';
  let config, lastRoute='', lastBatch='', since=0;
  const send=msg=>chrome.runtime.sendMessage(msg).catch(()=>null);
  const statusPath=/^\/([a-z0-9_]{1,15})\/status\/([1-9][0-9]{0,19})$/i;
  let stage='', miss='';
  function note(code){
    if(code!==stage){stage=code;send({op:'stage',code});}
  }
  function account(){
    const profile=document.querySelector('nav a[aria-label="Profile"],nav a[aria-label="个人资料"],nav a[aria-label="個人檔案"],a[data-testid="AppTabBar_Profile_Link"]');
    if (!profile) return '';
    const path=new URL(profile.href);
    if(path.origin!=='https://x.com')return '';
    return /^\/([a-z0-9_]{1,15})$/i.exec(path.pathname)?.[1]?.toLowerCase()||'';
  }
  function route(path,who) {
    if(path==='/i/history'){
      const tab=document.querySelector('main [role="tab"][aria-selected="true"],[role="tab"][aria-selected="true"]')?.textContent.trim() || '';
      if(/^(Bookmarks|书签|書籤)$/i.test(tab))return 'bookmark';
      if(/^(Likes|喜欢|喜歡|点赞|按讚)$/i.test(tab))return 'like';
      return '';
    }
    if(statusPath.test(path))return 'history';
    return new Map([['/'+who,'post'],['/'+who+'/with_replies','reply'],['/'+who+'/likes','like'],['/i/bookmarks','bookmark']]).get(path);
  }
  function parse(article,who,kind,path){
    const rect=article.getBoundingClientRect();
    if(rect.height<1 || rect.bottom<1 || rect.top>=innerHeight || article.querySelector('[data-testid="placementTracking"]'))return;
    miss='link';
    const name=article.querySelector('[data-testid="User-Name"]');
    const time=article.querySelector('time[datetime]');
    const link=time?.closest('a');
    if(!link || (name&&!name.contains(link)&&kind!=='history'))return;
    const url=new URL(link.href);
    const match=statusPath.exec(url.pathname);
    if(!match||url.origin!=='https://x.com')return;
    const [,author,id]=match;
    if(!name){
      const byline=article.querySelector('a[href^="/"]:not([href*="/status/"])');
      if(!byline||new URL(byline.href).pathname.toLowerCase()!=='/'+author.toLowerCase())return;
    }
    miss='evidence';
    if(kind==='history' && path!==url.pathname.toLowerCase())return;
    if ((kind==='post'||kind==='reply') && author.toLowerCase()!==who)return;
    if(kind==='like'&&!article.querySelector('[data-testid="unlike"],[aria-label$=". Liked"]'))return;
    if(kind==='bookmark'&&!article.querySelector('[data-testid="removeBookmark"],[aria-label="Bookmarked"],[aria-label="已加入书签"]'))return;
    const reply=!!article.querySelector('[data-testid="replyingTo"]') ||
      Array.from(article.querySelectorAll('div[dir],span')).some(e=>!e.closest('[data-testid="tweetText"]') && /^(Replying to |正在回复|回复给 |回覆給 )/.test(e.textContent));
    if(kind==='reply'&&!reply)return;
    if(kind==='post'&&reply)return;
    const body=article.querySelector('[data-testid="tweetText"]');
    const text=body&&!body.closest('div[role="link"]') ? body.innerText.slice(0,4000):'';
    return {kind,id,author,text,published:time.dateTime,partial:true};
  }
  const current=()=>location.pathname.toLowerCase().replace(/\/$/,'');
  async function scan(force=false){
    if(document.hidden||location.origin!=='https://x.com')return;
    const path=current(),who=account();
    if(!who)return note('account');
    const kind=route(path,who), key=path+'|'+who+'|'+kind;
    if(key!==lastRoute){lastRoute=key;lastBatch='';since=Date.now();return;}
    if(!kind)return note('idle');
    if(Date.now()-since<(kind==='history'?5000:1300))return;
    if(!config || force || Date.now()-config.checked>30000){
      const data=await send({op:'probe'});config=data?.ok?{...data,checked:Date.now()}:null;
    }
    if(!config)return;
    if(config.paused||who!==config.account||!config.kinds.includes(kind))return note('scope');
    if(current()!==path||account()!==who||route(path,who)!==kind||document.hidden)return;
    const root=document.querySelector('main [data-testid="primaryColumn"]')||document.querySelector('main');
    if(!root)return note('column');
    miss='articles';
    const entries=Array.from(root.querySelectorAll('article')).map(e=>parse(e,who,kind,path)).filter(Boolean).slice(0,20);
    const hash=JSON.stringify(entries);
    if(!entries.length)return note(miss);
    if(!force&&lastBatch===hash)return;
    const response=await send({op:'observe',account:who,category:kind,entries,path});
    if(response?.ok){lastBatch=hash;stage='ok';}else if(!response)note('error');
  }
  chrome.runtime.onMessage.addListener(msg=>{if(msg.refresh)scan(true);});
  document.addEventListener('visibilitychange',()=>{since=Date.now();});
  setInterval(()=>scan().catch(()=>note('error')),1800);
})();
