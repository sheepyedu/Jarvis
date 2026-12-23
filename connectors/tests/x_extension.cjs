// Simulate Chrome APIs and a minimal DOM using invented posts only.
const vm=require('node:vm'),fs=require('node:fs'),assert=require('node:assert/strict');
const dir=__dirname+'/../jarvis_connectors/x/extension/';
let clock=0, route='/i/history', tab='Bookmarks', who='alice', author='peer',bookmark=true,like=false,reply=false,hidden=false;
let tick,worker,accepted=[];
const context={URL,chrome:{runtime:{id:'test',onMessage:{addListener:f=>worker=f},onInstalled:{addListener(){}},sendNativeMessage(host,msg,callback){
  assert.equal(host,'local.jarvis.x');
  if(msg.op==='probe')callback({ok:true,account:'alice',kinds:['post','reply','bookmark','like','history']});
  else {accepted.push(msg);callback({ok:true,new:1,observed:1});}
}},action:{onClicked:{addListener(){}},setTitle:async()=>{},setBadgeText:async()=>{}}}};
vm.runInNewContext(fs.readFileSync(dir+'worker.js','utf8'),context);
const article={
  getBoundingClientRect:()=>({height:40,bottom:50,top:10}),
  querySelector(s){
    if(s.includes('User-Name')) return {contains:()=>true};
    if(s.includes('time[')) return {closest:()=>({href:'https://x.com/'+author+'/status/42'}),dateTime:'2025-01-01T01:00:00Z'};
    if(s.includes('removeBookmark'))return bookmark;
    if(s.includes('unlike'))return like;
    if(s.includes('replyingTo'))return reply;
    if(s.includes('tweetText'))return {innerText:'sample',closest:()=>null};
    return null;
  },querySelectorAll:()=>[]
};
const doc={addEventListener(){},get hidden(){return hidden},querySelector(s){
  if(s.includes('Profile_Link'))return {href:'https://x.com/'+who};
  if(s.includes('aria-selected'))return {textContent:tab};
  if(s.includes('primaryColumn'))return {querySelectorAll:()=>[article]};
}};
vm.runInNewContext(fs.readFileSync(dir+'observe.js','utf8'),{
 URL,Date:{now:()=>clock},innerHeight:600,document:doc,location:{origin:'https://x.com',get pathname(){return route}},
 chrome:{runtime:{onMessage:{addListener(){}},sendMessage:msg=>new Promise(resolve=>{
 const pending=worker(msg,{id:'test',tab:{id:5},frameId:0,url:'https://x.com/i/history'},resolve);
 if(!pending)resolve(null);
 })}},setInterval:f=>tick=f
});
async function scan(){await tick();clock+=6000;await tick();await tick();}
(async()=>{
 await scan();assert.equal(accepted.length,1);
 tab='Likes';await scan();assert.equal(accepted.length,1);
 like=true;await scan();
 route='/home';await scan();
 route='/i/chat';await scan();
 route='/alice';author='alice';await scan();
 route='/alice/with_replies';reply=true;await scan();
 route='/peer/status/42';author='peer';await scan();
 who='mallory';route='/i/bookmarks';await scan();
 hidden=true;who='alice';await scan();
 assert.deepEqual(accepted.map(m=>m.category),['bookmark','like','post','reply','history']);
 console.log('PASS X extension filtering, deduplication and message routing');
})().catch(err=>{console.error(err);process.exitCode=1});
