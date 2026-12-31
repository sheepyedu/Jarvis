const HOST = 'local.jarvis.x';
function badge(tabId, text, title) {
  chrome.action.setBadgeText({tabId, text}).catch(()=>{});
  chrome.action.setTitle({tabId, title:'MemoraX Work X · '+title}).catch(()=>{});
}
chrome.runtime.onMessage.addListener((msg, sender, respond) => {
  if (sender.id !== chrome.runtime.id || !sender.tab || sender.frameId !== 0 || sender.tab.incognito) return;
  const u = new URL(sender.url);
  if (u.origin !== 'https://x.com') return;
  if(msg.op==='stage'){
    const labels={account:'等待账号识别',scope:'未开启此类别或账号不匹配',idle:'等待指定页面',column:'等待主栏',articles:'暂无可见帖子',link:'等待作者和时间链接',evidence:'未检测到类别标记',error:'解析异常'};
    if(Object.hasOwn(labels,msg.code))badge(sender.tab.id,'',labels[msg.code]);
    respond({ok:true});return;
  }
  const account = String(msg.account || '').toLowerCase();
  const scope = new Map([
    ['/'+account,'post'], ['/'+account+'/with_replies','reply'],
    ['/'+account+'/likes','like'], ['/i/bookmarks','bookmark']
  ]);
  // In a single-page app sender.url may still be the initial document URL.
  // The isolated top-frame script supplies only its allowlisted location.pathname.
  const path=(msg.path || u.pathname).toLowerCase().replace(/\/$/,'');
  if (path==='/i/history' && ['bookmark','like'].includes(msg.category))scope.set(path,msg.category);
  if (/^\/[a-z0-9_]{1,15}\/status\/[0-9]+$/.test(path) && msg.entries?.every(e=>'/'+e.author.toLowerCase()+'/status/'+e.id===path))scope.set(path,'history');
  if(msg.op!=='probe' && (msg.op!=='observe' || !scope.has(path) || scope.get(path)!==msg.category))return;
  const packet=msg.op==='probe'?{op:'probe'}:{op:'observe',account,category:msg.category,entries:msg.entries};
  chrome.runtime.sendNativeMessage(HOST,packet,result=>{
    const failed=chrome.runtime.lastError;
    if(failed||!result?.ok)badge(sender.tab.id,'!',failed?'本机接收端不可用':result?.error||'连接失败');
    else if(msg.op==='observe')badge(sender.tab.id,String(result.observed),'上次提交 '+result.observed+' 条，新增 '+result.new+' 条');
    else if(result.paused)badge(sender.tab.id,'II','已暂停');
    respond(failed?{ok:false,error:'native_host_unavailable'}:result);
  });
  return true;
});
chrome.runtime.onInstalled.addListener(()=>chrome.action.setBadgeBackgroundColor({color:'#126956'}));
chrome.action.onClicked.addListener(tab=>{
  if(tab.id)chrome.tabs.sendMessage(tab.id,{refresh:true}).catch(()=>{});
});
