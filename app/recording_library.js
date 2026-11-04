/* Persistent recordings: native private WAV files, or browser IndexedDB. */
(function(root,factory){var api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.RecordingLibrary=api;})(typeof globalThis!=='undefined'?globalThis:this,function(){
  'use strict';
  function title(value){return String(value||'').replace(/[\x00-\x1f]/g,' ').trim().slice(0,80)||'未命名录音';}
  function exportName(item){return (item.source==='simulated'?'simulated_':'')+(String(item.complete)==='true'?'':'incomplete_')+title(item.title).replace(/[/\\:*?"<>|]/g,'_')+'.wav';}
  function duration(item){var seconds=Number(item.saved_samples)/Number(item.rate||16000);return Math.floor(seconds/60)+':'+String(Math.floor(seconds%60)).padStart(2,'0');}
  function browserStore(indexedDB){
    var opening;
    function db(){
      if(!indexedDB)return Promise.reject(new Error('当前浏览器不能保存录音，请使用 Android App 或直接导出 WAV'));
      if(!opening)opening=new Promise(function(resolve,reject){var r=indexedDB.open('tang-recordings-v1',1);r.onupgradeneeded=function(){r.result.createObjectStore('recordings',{keyPath:'id'});};r.onsuccess=function(){resolve(r.result);};r.onerror=function(){opening=null;reject(r.error);};});return opening;
    }
    function run(mode,work){return db().then(function(database){return new Promise(function(resolve,reject){var tx=database.transaction('recordings',mode),request=work(tx.objectStore('recordings'));tx.oncomplete=function(){resolve(request.result);};tx.onerror=tx.onabort=function(){reject(tx.error||new Error('录音保存未完成，请检查手机剩余空间'));};});});}
    return {list:function(){return run('readonly',function(s){return s.getAll();}).then(function(items){return items.sort(function(a,b){return Number(b.created)-Number(a.created);});});},
      get:function(id){return run('readonly',function(s){return s.get(id);});},put:function(item){return run('readwrite',function(s){return s.put(item);});}};
  }
  function init(options){
    var doc=options.document||document,native=options.native,store=options.store||browserStore(typeof indexedDB!=='undefined'?indexedDB:null);
    var jobs={},ticket=0,active=null,latest=null,unsaved=null,entries=[],url=null,capturing=false;
    var selected=null,phase='idle',position=0,total=0,dragging=false,playGeneration=0,playButtons={};
    function el(id){return doc.getElementById(id);}
    if(!el('recordingList'))return null;
    function message(text){el('recordingLibraryState').textContent=text;}
    function call(method,args){return new Promise(function(resolve,reject){
      var id=--ticket,timer=setTimeout(function(){delete jobs[id];reject(new Error('手机文件操作超时，请重试'));},15000);
      jobs[id]={resolve:resolve,reject:reject,timer:timer};try{native[method].apply(native,[id].concat(args||[]));}catch(e){delete jobs[id];clearTimeout(timer);reject(e);}
    });}
    function clock(ms){var seconds=Math.floor(Math.max(0,ms||0)/1000);return Math.floor(seconds/60)+':'+String(seconds%60).padStart(2,'0');}
    function updateTransport(){
      el('recordingTransport').className=selected?'recording-transport':'recording-transport hidden';
      el('recordingNowTitle').textContent=selected?selected.title:'选择一段录音';
      el('recordingPlaybackState').textContent=({loading:'正在加载',playing:'播放中',paused:'已暂停',ended:'已结束',error:'播放失败'})[phase]||'待播放';
      el('btnPlaybackToggle').textContent=phase==='playing'?'暂停':phase==='paused'?'继续播放':'播放';
      el('btnPlaybackToggle').disabled=!selected||phase==='loading'||capturing;
      el('recordingSeek').disabled=!selected||phase==='loading'||capturing||total<=0||(native&&typeof native.recordingSeek!=='function');
      el('recordingSeek').max=Math.max(1,total);
      if(!dragging)el('recordingSeek').value=Math.min(total,position);
      el('recordingPlaybackTime').textContent=clock(dragging?Number(el('recordingSeek').value):position)+' / '+clock(total);
      Object.keys(playButtons).forEach(function(id){var b=playButtons[id];b.textContent=selected&&selected.id===id?(phase==='playing'?'暂停':phase==='loading'?'加载中…':'播放'):'播放';b.disabled=capturing||phase==='loading';});
    }
    function event(e){
      if(e.kind.indexOf('recording-')!==0)return false;
      var job=jobs[e.ticket];
      if(job){delete jobs[e.ticket];clearTimeout(job.timer);if(e.kind==='recording-error')job.reject(new Error(e.value));else try{job.resolve(JSON.parse(e.value));}catch(error){job.reject(error);}}
      else if(e.kind==='recording-error'||e.kind==='recording-exported')message(e.value);
      if(e.kind==='recording-error'&&active)active.failed=true;
      if(e.kind==='recording-playback')try{
        var state=JSON.parse(e.value);
        if(selected&&selected.id===state.id&&state.state!=='stopped'){phase=state.state;position=Math.max(0,state.positionMs||0);if(state.durationMs>0)total=state.durationMs;if(phase==='ended')position=total;if(phase==='error')message('播放失败，请重试或导出WAV。');updateTransport();}
      }catch(error){message('播放状态读取失败，请重试。');}
      return true;
    }
    function stopPlayback(){
      playGeneration++;
      if(native){if(typeof native.recordingStop==='function')native.recordingStop();else native.recordingPause();}
      else{el('recordingPlayer').pause();if(url){URL.revokeObjectURL(url);url=null;}el('recordingPlayer').removeAttribute('src');}
      selected=null;phase='idle';position=total=0;dragging=false;updateTransport();
    }
    function pause(){if(native)native.recordingPause();else el('recordingPlayer').pause();phase='paused';updateTransport();}
    function draw(){
      var list=el('recordingList');list.innerHTML='';playButtons={};el('recordingCount').textContent=entries.length+' 段';
      el('recordingEmpty').className=entries.length?'note hidden':'note';
      entries.forEach(function(item){
        var row=doc.createElement('article');row.className='recording-item';
        var name=doc.createElement('strong');name.textContent=item.title;row.appendChild(name);
        var detail=doc.createElement('p');detail.className='note';detail.textContent=new Date(Number(item.created)).toLocaleDateString()+' · '+duration(item);row.appendChild(detail);
        var integrity=doc.createElement('p');integrity.className='recording-integrity'+(String(item.complete)==='true'?'':' incomplete');
        integrity.textContent=(item.source==='simulated'?'模拟音频 · ':['fpga','hardware','esp32-c3'].indexOf(item.source)>=0?'FPGA 音频 · ':'来源未确认 · ')+(String(item.complete)==='true'?'连续无缺口':String(item.interrupted)==='true'?'连接或保存中断，已保留收到的部分':'不完整，'+(item.gap_events||0)+' 处缺口');row.appendChild(integrity);
        var controls=doc.createElement('div');controls.className='row recording-row-actions';
        var playButton=doc.createElement('button');playButton.type='button';playButton.textContent='播放';playButton.addEventListener('click',function(){
          if(selected&&selected.id===item.id&&phase==='playing'){pause();return;}
          play(item).catch(function(e){if(selected&&selected.id===item.id){phase='error';message('播放失败：'+e.message);updateTransport();}});
        });controls.appendChild(playButton);playButtons[item.id]=playButton;
        var more=doc.createElement('details');more.className='recording-actions';var summary=doc.createElement('summary');summary.textContent='更多';more.appendChild(summary);
        function button(text,handler){var b=doc.createElement('button');b.type='button';b.textContent=text;b.addEventListener('click',handler);more.appendChild(b);return b;}
        button('导出 WAV',function(){exportItem(item).catch(function(e){message('导出失败：'+e.message);});});
        var editor=doc.createElement('div');editor.className='recording-rename hidden';
        button('重命名',function(){editor.className='recording-rename';input.focus();});
        var fileInfo=doc.createElement('p');fileInfo.className='note';fileInfo.textContent=new Date(Number(item.created)).toLocaleString()+' · '+(Number(item.bytes)/1024).toFixed(1)+' KB';more.appendChild(fileInfo);
        var input=doc.createElement('input');input.type='text';input.maxLength=80;input.value=item.title;input.setAttribute('aria-label','录音名称');editor.appendChild(input);
        var save=doc.createElement('button');save.type='button';save.textContent='保存名称';save.addEventListener('click',async function(){
          save.disabled=true;try{if(native)await call('recordingRename',[item.id,title(input.value)]);else{item.title=title(input.value);await store.put(item);}if(selected&&selected.id===item.id)selected.title=title(input.value);await refresh();message('名称已保存。');}catch(e){message(e.message);save.disabled=false;}
        });editor.appendChild(save);controls.appendChild(more);row.appendChild(controls);row.appendChild(editor);list.appendChild(row);
      });updateTransport();
    }
    async function refresh(){
      try{entries=native?await call('recordingList'):await store.list();if(entries.length&&!latest)latest=entries[0].id;draw();}
      catch(e){message(e.message);}
    }
    async function play(item){
      if(capturing)throw new Error('请先停止录音再回放');
      if(selected&&selected.id===item.id&&phase==='paused'){
        phase='loading';updateTransport();if(native)await call('recordingPlay',[item.id]);else{await el('recordingPlayer').play();phase='playing';updateTransport();}return;
      }
      stopPlayback();var generation=playGeneration;selected=item;phase='loading';total=Number(item.saved_samples)/Number(item.rate||16000)*1000;position=0;updateTransport();
      if(native){await call('recordingPlay',[item.id]);return;}
      var stored=await store.get(item.id);if(generation!==playGeneration)return;if(!stored||!stored.blob)throw new Error('录音文件不存在');
      url=URL.createObjectURL(stored.blob);el('recordingPlayer').src=url;await el('recordingPlayer').play();if(generation!==playGeneration)return;phase='playing';updateTransport();
    }
    async function exportItem(item){
      if(native){await call('recordingExport',[item.id]);message('请选择 WAV 的保存位置。');return;}
      var stored=item.blob?item:await store.get(item.id);if(!stored||!stored.blob)throw new Error('录音文件不存在');
      var href=URL.createObjectURL(stored.blob),a=doc.createElement('a');a.href=href;a.download=exportName(item);doc.body.appendChild(a);a.click();doc.body.removeChild(a);setTimeout(function(){URL.revokeObjectURL(href);},2000);message('已生成 WAV 导出文件。');
    }
    async function begin(name,source){
      if(active)throw new Error('上一段录音尚在保存，请稍候');stopPlayback();
      var item={id:'rec-'+Date.now()+'-'+Math.random().toString(16).slice(2,10),title:title(name),created:Date.now(),rate:16000,source:source||'unknown'};
      if(native)await call('recordingBegin',[item.id,item.title,item.rate,item.source]);
      active=item;latest=null;unsaved=null;capturing=true;draw();message('正在接收，停止后自动保存。');
      return native?{retainSamples:2048,onChunk:function(samples){
        var pcm=new Uint8Array(samples.length*2),view=new DataView(pcm.buffer);for(var i=0;i<samples.length;i++)view.setInt16(i*2,samples[i],true);
        native.recordingAppend(item.id,options.encode(pcm));
      }}:{};
    }
    async function finish(assembler,interrupted){
      if(!active)return;var item=active;active=null;capturing=false;
      var stats=assembler.summary();stats.interrupted=!!interrupted||!!item.failed;
      try{
        if(native)item=await call('recordingFinish',[item.id,JSON.stringify(stats)]);
        else{Object.assign(item,stats,{complete:stats.complete&&!stats.interrupted,saved_samples:stats.samples,bytes:stats.samples*2,blob:new Blob([assembler.toWav()],{type:'audio/wav'})});await store.put(item);}
        latest=item.id;message('已保存到我的录音'+(String(item.complete)==='true'?'。':'（不完整）。'));await refresh();return item;
      }catch(e){if(!native&&item.blob){unsaved=item;latest=item.id;}message('自动保存失败：'+e.message+'；请保留当前页面并导出录音。');throw e;}finally{draw();}
    }
    el('btnRecordingsRefresh').addEventListener('click',refresh);
    el('recordingPlayer').className='hidden';
    el('btnPlaybackToggle').addEventListener('click',function(){if(!selected)return;if(phase==='playing')pause();else play(selected).catch(function(e){phase='error';message(e.message);updateTransport();});});
    el('recordingSeek').addEventListener('input',function(){dragging=true;updateTransport();});
    el('recordingSeek').addEventListener('change',function(){
      dragging=false;if(!selected)return;if(phase==='ended')phase='paused';position=Math.min(total,Math.max(0,Number(this.value)));if(native)native.recordingSeek(Math.floor(position));else el('recordingPlayer').currentTime=position/1000;updateTransport();
    });
    el('recordingPlayer').addEventListener('timeupdate',function(){if(native||!selected||phase==='loading')return;position=el('recordingPlayer').currentTime*1000;updateTransport();});
    el('recordingPlayer').addEventListener('loadedmetadata',function(){if(!native&&selected){total=el('recordingPlayer').duration*1000;updateTransport();}});
    el('recordingPlayer').addEventListener('ended',function(){if(!native&&selected){phase='ended';position=total;updateTransport();}});
    el('recordingPlayer').addEventListener('pause',function(){if(!native&&selected&&phase==='playing'){phase='paused';updateTransport();}});
    el('recordingPlayer').addEventListener('error',function(){if(!native&&selected){phase='error';message('音频解码失败，请重试或导出WAV。');updateTransport();}});
    refresh();
    return {event:event,begin:begin,finish:finish,refresh:refresh,hasActive:function(){return !!active;},
      exportLatest:async function(){var item=unsaved||entries.find(function(e){return e.id===latest;});if(!item)throw new Error('请先停止录音并等待保存完成');await exportItem(item);}};
  }
  return {init:init,browserStore:browserStore,title:title,exportName:exportName,duration:duration};
});
