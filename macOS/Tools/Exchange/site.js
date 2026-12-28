const list = document.querySelector('#list'), form = document.querySelector('form')
async function refresh(){
  const entries = await (await fetch('index.json',{cache:'no-store'})).json()
  list.replaceChildren()
  for(const entry of entries){
    const item = document.createElement('article')
    for (const [tag,text] of [['small','第三方'],['h2',entry.name],['p',entry.scope]]){
      const element=document.createElement(tag)
      element.textContent=text
      item.append(element)
    }
    for (const [ext,caption] of [['zip','下载完整包 ↓'],['json','导入文件 ↓']]){
      if (ext === 'zip' && entry.hasKit === false) continue
      const link=document.createElement('a')
      link.href='packages/'+encodeURIComponent(entry.id)+'.'+ext
      link.textContent=caption
      link.download=''
      item.append(link)
    }
    list.append(item)
  }
}
const refreshButton=document.querySelector('#refresh')
refreshButton.onclick=async()=>{
  refreshButton.disabled=true
  try{ await refresh() }
  catch{list.textContent='目录暂时不可用，请稍后刷新。'}
  finally{refreshButton.disabled=false}
}
refreshButton.click()
form.onsubmit=async e=>{
 e.preventDefault()
 const out=form.querySelector('output')
 const button=form.querySelector('button')
 button.disabled=true
 try{
   const response=await fetch('share',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(Object.fromEntries(new FormData(form)))})
   if(!response.ok)throw Error()
   const ticket=(await response.json()).ticket
   form.reset()
   out.textContent='已提交审核 · '+ticket
 } catch {out.textContent='未提交，请检查字数、链接、敏感内容或稍后再试。'}
 finally {button.disabled=false}
}
