/* Online catalogue and offline score reader. No device commands live here. */
(function(root,factory){
  var api=factory();
  if(typeof module==='object'&&module.exports)module.exports=api;else root.ScoreLibrary=api;
})(typeof globalThis!=='undefined'?globalThis:this,function(){
  'use strict';
  var CACHE_KEY='tang-score-library-v1',MAX_FILE=1048576,MAX_CACHE=2097152;
  function encode(bytes){var s='';for(var i=0;i<bytes.length;i++)s+=String.fromCharCode(bytes[i]);return btoa(s);}
  function decode(value){var s=atob(value),b=new Uint8Array(s.length);for(var i=0;i<s.length;i++)b[i]=s.charCodeAt(i);return b;}
  function xml(value){return String(value).replace(/[&<>"']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&apos;'}[c];});}
  function validate(entry,bytes,codec){
    if(!bytes||!bytes.length||bytes.length>MAX_FILE)throw new Error('曲谱文件为空或超过 1 MiB');
    if(entry.crc32!==undefined&&(codec.crc32Ieee(bytes)>>>0)!==(entry.crc32>>>0))throw new Error('来源文件已变化，校验未通过；请保留当前曲谱');
    var magic=String.fromCharCode.apply(null,bytes.subarray(0,4));
    if(entry.format==='midi'){if(magic!=='MThd')throw new Error('下载内容不是 MIDI 曲谱');}
    else if(entry.format==='mxl'){if(bytes[0]!==80||bytes[1]!==75)throw new Error('下载内容不是 MXL 曲谱');}
    else if(entry.format==='fsc'){codec.parseScore(bytes);}
    else throw new Error('不支持的曲谱格式');
    return bytes;
  }
  function Cache(storage,codec){
    var items={};
    try{
      var raw=storage&&storage.getItem(CACHE_KEY);
      if(raw&&raw.length<=MAX_CACHE){var saved=JSON.parse(raw);if(saved.version===1&&saved.items)items=saved.items;}
    }catch(e){/* Unavailable storage does not stop reading or device control. */}
    this.get=function(entry){
      if(entry.data)return validate(entry,decode(entry.data),codec);
      var item=items[entry.id];if(!item||typeof item.data!=='string')return null;
      try{var bytes=decode(item.data);if((codec.crc32Ieee(bytes)>>>0)!==(item.crc32>>>0))throw new Error();return validate(entry,bytes,codec);}
      catch(e){delete items[entry.id];return null;}
    };
    this.put=function(entry,bytes){
      validate(entry,bytes,codec);
      var next=Object.assign({},items);next[entry.id]={data:encode(bytes),crc32:codec.crc32Ieee(bytes)>>>0,savedAt:new Date().toISOString()};
      var value=JSON.stringify({version:1,items:next});
      if(value.length>MAX_CACHE)throw new Error('离线空间已满，请移除不需要的曲谱后重试');
      if(!storage)throw new Error('当前环境无法保存离线曲谱');
      storage.setItem(CACHE_KEY,value);items=next;
    };
    this.remove=function(entry){
      var next=Object.assign({},items);delete next[entry.id];
      if(storage)storage.setItem(CACHE_KEY,JSON.stringify({version:1,items:next}));items=next;
    };
  }
  function search(entries,query,filter,cache){
    query=String(query||'').trim().toLocaleLowerCase();
    return entries.filter(function(e){
      return (!query||[e.title,e.originalTitle,e.composer].join(' ').toLocaleLowerCase().indexOf(query)>=0)&&
        (filter!=='practice'||!!e.practice)&&(filter!=='saved'||!!cache.get(e));
    });
  }
  function exercise(entry,bytes,codec,importer,keymap){
    if(!entry.practice)throw new Error('这份原谱暂未适配八键练习');
    var score,result;
    if(entry.format==='midi'){
      result=importer.preview(importer.parse(bytes),Object.assign({},entry.practice,{keymap:keymap,name:entry.title}),codec);
      score=codec.parseScore(result.bytes);
    }else{
      score=codec.parseScore(bytes);result=importer.analyze(score.notes,keymap);result.bytes=bytes;
    }
    return {score:score,result:result};
  }
  function exerciseSvg(score,keymap){
    var ppq=score.ticks_per_beat,at=0,end=0,notes=[];
    score.notes.forEach(function(n){at+=n[0];if(n[2]){notes.push({at:at,end:at+n[3],pitch:n[1]});end=Math.max(end,at+n[3]);}});
    if(!notes.length||end>ppq*4*128)throw new Error('请选择有音符的短练习片段');
    var systems=Math.ceil(end/(ppq*4)),height=systems*226+8;
    var out='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 360 '+height+'" role="img" aria-label="'+xml(score.name)+' 八键节奏谱"><title>'+xml(score.name)+'：横向为拍，纵向为琴键</title>';
    for(var s=0;s<systems;s++){
      var top=s*226+26,lo=s*ppq*4,hi=lo+ppq*4;
      out+='<text x="48" y="'+(top-10)+'" fill="#666666" font-size="11" font-family="sans-serif">第 '+(s*4+1)+'–'+(s*4+4)+' 拍</text>';
      keymap.forEach(function(p,k){
        var y=top+k*24;
        out+='<rect x="48" y="'+y+'" width="300" height="24" fill="'+(k%2?'#f3f3f3':'#fafafa')+'"/>';
        out+='<text x="2" y="'+(y+16)+'" fill="#444444" font-size="11" font-family="sans-serif">K'+(k+1)+' '+xml(['C','C♯','D','D♯','E','F','F♯','G','G♯','A','A♯','B'][p%12]+(Math.floor(p/12)-1))+'</text>';
      });
      for(var beat=0;beat<=4;beat++)out+='<path d="M '+(48+beat*75)+' '+top+' v 192" stroke="#d7d7d7" stroke-width="1"/>';
      notes.forEach(function(n){
        if(n.at>=hi||n.end<=lo)return;
        var k=keymap.indexOf(n.pitch);if(k<0)throw new Error('练习谱包含未映射音高');
        var x=48+(Math.max(n.at,lo)-lo)/ppq*75,w=(Math.min(n.end,hi)-Math.max(n.at,lo))/ppq*75;
        out+='<rect class="exercise-note" data-pitch="'+n.pitch+'" data-start="'+n.at+'" data-end="'+n.end+'" x="'+x.toFixed(3)+'" y="'+(top+k*24+4)+'" width="'+Math.max(1,w).toFixed(3)+'" height="16" rx="3" fill="#171717"/>';
      });
    }
    return out+'</svg>';
  }
  function init(options){
    var doc=options.document||document,entries=options.catalog,codec=options.codec,importer=options.importer;
    var storage;try{storage=options.storage||localStorage;}catch(e){}
    var cache=new Cache(storage,codec),selected=null,currentBytes=null,generation=0,renderer=null,loading=null,zoom=0.75,fetchJob=null,pendingFetch=null,deferred=null;
    function el(id){return doc.getElementById(id);}
    if(!el('libraryList'))return null;
    function text(id,value){el(id).textContent=value;}
    function cached(entry){return !!cache.get(entry);}
    function drawList(){
      var list=el('libraryList');list.innerHTML='';
      var found=search(entries,el('librarySearch').value,el('libraryFilter').value,cache);
      text('libraryCount',found.length+' 首');
      found.forEach(function(entry){
        var b=doc.createElement('button');b.type='button';b.className='score-tile'+(selected&&selected.id===entry.id?' selected':'');
        b.setAttribute('aria-pressed',String(!!selected&&selected.id===entry.id));
        var title=doc.createElement('strong');title.textContent=entry.title;
        var author=doc.createElement('span');author.textContent=entry.composer;
        var tag=doc.createElement('small');tag.textContent=(entry.practice?'八键练习':'原谱阅读')+(entry.data?' · 内置':cached(entry)?' · 已保存':' · 在线');
        b.appendChild(title);b.appendChild(author);b.appendChild(tag);b.addEventListener('click',function(){select(entry);});list.appendChild(b);
      });
      el('libraryEmpty').className=found.length?'note hidden':'note';
    }
    function ensureRenderer(){
      if(typeof opensheetmusicdisplay!=='undefined')return Promise.resolve(opensheetmusicdisplay);
      if(loading)return loading;
      loading=new Promise(function(resolve,reject){
        var script=doc.createElement('script'),timer=setTimeout(function(){script.remove();loading=null;reject(new Error('阅读器加载超时，请刷新后重试'));},20000);
        script.src='vendor/osmd-2.2.1.min.js';script.async=true;
        script.onload=function(){clearTimeout(timer);if(typeof opensheetmusicdisplay==='undefined'){loading=null;reject(new Error('阅读器加载失败'));}else resolve(opensheetmusicdisplay);};
        script.onerror=function(){clearTimeout(timer);script.remove();loading=null;reject(new Error('阅读器未能加载，请检查 App 资源'));};
        doc.head.appendChild(script);
      });return loading;
    }
    async function engrave(entry,bytes,token){
      if(options.beforeRead)options.beforeRead();
      var content;
      if(entry.format!=='mxl'){
        var svg=exerciseSvg(exercise(entry,bytes,codec,importer,entry.practice.keymap).score,entry.practice.keymap);
        if(token!==generation)return;
        var notation=el('scoreNotation');notation.innerHTML=svg;
        renderer={Zoom:zoom,render:function(){notation.firstElementChild.style.width=(this.Zoom/0.75*100)+'%';}};renderer.render();
        text('readerState','八键节奏谱 · 横向为拍，纵向为琴键；静态读谱');el('btnLibraryPrepare').disabled=false;
        return;
      }
      content=new Blob([bytes],{type:'application/octet-stream'});
      var engine=await ensureRenderer();if(token!==generation)return;
      if(options.beforeRead)options.beforeRead();
      var host=el('scoreNotation');host.innerHTML='';
      var render=new engine.OpenSheetMusicDisplay(host,{autoResize:false,backend:'svg',drawingParameters:'compact',drawTitle:false,drawSubtitle:false,drawComposer:false,drawLyricist:false,drawPartNames:false});
      render.Zoom=zoom;
      await render.load(content);if(token!==generation)return;
      if(options.beforeRead)options.beforeRead();
      renderer=render;if(host.clientWidth)render.render();
      text('readerState',entry.format==='mxl'?'原版记谱 · 可缩放阅读':'练习节选谱 · 与准备导入的音符一致');
      el('btnLibraryPrepare').disabled=!entry.practice;
    }
    async function showBytes(entry,bytes,token,status){
      if(token!==generation)return;
      currentBytes=bytes;text('readerState',status+'，正在排谱…');
      if(options.readingBusy&&options.readingBusy()){deferred={entry:entry,bytes:bytes,token:token};text('readerState','曲谱已下载；录音结束后自动显示谱面。');return;}
      deferred=null;
      try{await engrave(entry,bytes,token);}catch(e){if(token===generation){text('readerState','排谱失败：'+e.message);el('btnLibraryPrepare').disabled=!entry.practice;}}
    }
    async function fetchSelected(){
      if(!selected||selected.data)return;
      if(fetchJob){
        pendingFetch=selected.id;text('readerState','正在等待曲谱下载…');el('btnLibraryFetch').disabled=true;
        return;
      }
      var entry=selected,token=++generation;
      fetchJob=entry;
      el('btnLibraryFetch').disabled=true;text('readerState','正在下载曲谱，请保持互联网可用…');
      try{
        var bytes=validate(entry,await options.download(entry.url),codec);
        var notice='已保存，可离线阅读';
        try{cache.put(entry,bytes);}catch(e){notice='已下载，但未保存离线副本：'+e.message;}
        drawList();if(!selected||selected.id!==entry.id)return;
        pendingFetch=null;text('readerCache',notice);el('btnLibraryRemove').disabled=!cached(entry);
        await showBytes(entry,bytes,generation,'下载完成');
      }catch(e){if(selected&&selected.id===entry.id)text('readerState','下载未完成：'+e.message+(currentBytes?'；当前仍保留已打开的版本':'。可使用内置练习，或联网后重试'));}
      finally{
        fetchJob=null;if(selected&&selected.id===entry.id)el('btnLibraryFetch').disabled=false;
        var next=pendingFetch;pendingFetch=null;
        if(next&&selected&&next===selected.id&&!selected.data)fetchSelected();
      }
    }
    async function select(entry){
      try{if(options.beforeSelect)options.beforeSelect();}catch(error){text('libraryPrepared',error.message);return;}
      selected=entry;renderer=null;currentBytes=null;deferred=null;var token=++generation;
      el('libraryBrowser').className='card library-card reading';el('btnLibraryBrowse').className='';
      el('scoreReader').className='card score-reader';el('scoreNotation').innerHTML='';
      text('readerTitle',entry.title);text('readerAuthor',entry.composer);text('readerOriginalTitle',entry.originalTitle||entry.title);
      text('readerEdition',entry.practice?entry.edition:'原谱阅读；暂未提供八键练习版');
      text('readerLicense',entry.license);text('readerSource',entry.sourceName);
      text('readerSourceUrl',entry.source);text('readerCache',entry.data?'内置曲谱，可离线阅读':cached(entry)?'已保存，可离线阅读':'尚未保存');
      text('readerRequiredKeys',entry.practice?'练习键位：'+entry.practice.keymap.map(codec.noteName).join(' · '):'原谱阅读不会改变设备键位。');
      el('btnLibraryFetch').disabled=!!entry.data;el('btnLibraryRemove').disabled=!!entry.data||!cached(entry);el('btnLibraryPrepare').disabled=true;
      if(el('scoreReader').scrollIntoView)el('scoreReader').scrollIntoView({block:'start'});
      drawList();var bytes=cache.get(entry);
      if(bytes)await showBytes(entry,bytes,token,'正在读取');else await fetchSelected();
    }
    el('librarySearch').addEventListener('input',drawList);el('libraryFilter').addEventListener('change',drawList);
    el('btnLibraryFetch').addEventListener('click',fetchSelected);
    function browse(){
      try{if(options.beforeSelect)options.beforeSelect();}catch(error){text('libraryPrepared',error.message);return;}
      generation++;selected=null;currentBytes=null;renderer=null;el('scoreNotation').innerHTML='';el('scoreReader').className='card score-reader hidden';
      el('libraryBrowser').className='card library-card';el('btnLibraryBrowse').className='hidden';drawList();
      if(el('libraryBrowser').scrollIntoView)el('libraryBrowser').scrollIntoView({block:'start'});
    }
    el('btnLibraryClose').addEventListener('click',browse);el('btnLibraryBrowse').addEventListener('click',browse);
    el('btnLibraryRemove').addEventListener('click',function(){
      if(!selected||selected.data)return;
      try{cache.remove(selected);text('readerCache','已移除离线副本，本次打开的谱面仍可阅读');el('btnLibraryRemove').disabled=true;drawList();}
      catch(e){text('readerCache','移除失败：'+e.message);}
    });
    el('btnLibraryPrepare').addEventListener('click',function(){
      if(!selected||!currentBytes)return;
      try{var result=options.prepare(selected,currentBytes);if(result&&typeof result.then==='function')result.then(function(message){if(message)text('libraryPrepared',message);},function(error){text('libraryPrepared','准备未完成：'+error.message);});else text('libraryPrepared','待上传练习：'+selected.title);}
      catch(e){text('libraryPrepared',e.message);}
    });
    function setZoom(change){
      try{if(options.beforeRead)options.beforeRead();}catch(e){text('readerState',e.message);return;}
      zoom=Math.max(0.45,Math.min(1.25,Math.round((zoom+change)*100)/100));text('readerZoom',Math.round(zoom*100)+'%');if(renderer){renderer.Zoom=zoom;renderer.render();}
    }
    el('btnReaderSmaller').addEventListener('click',function(){setZoom(-0.1);});el('btnReaderLarger').addEventListener('click',function(){setZoom(0.1);});
    function resize(){
      try{if(options.beforeRead)options.beforeRead();}catch(e){return;}
      if(renderer&&el('tab-score').className.indexOf('active')>=0)renderer.render();
    }
    var resizeTimer;
    if(typeof window!=='undefined')window.addEventListener('resize',function(){clearTimeout(resizeTimer);resizeTimer=setTimeout(resize,180);});
    drawList();
    return {rendererEngine:ensureRenderer,select:select,cache:cache,refresh:drawList,resize:resize,canPrepare:function(){return !!(selected&&selected.practice&&currentBytes);},resumeReading:function(){if(deferred&&deferred.token===generation&&!(options.readingBusy&&options.readingBusy())){var saved=deferred;deferred=null;showBytes(saved.entry,saved.bytes,saved.token,'录音已保存');}}};
  }
  return {Cache:Cache,validate:validate,search:search,exercise:exercise,exerciseSvg:exerciseSvg,init:init,encode:encode,decode:decode};
});
