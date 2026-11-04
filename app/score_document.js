/* Bounded source-file reading. Everything runs on the phone, never on the ESP. */
(function(root){
  'use strict';
  var MAX_FILE=1048576,MAX_XML=2097152,MAX_NOTES=20000;
  function text(node,name,fallback){var el=node.getElementsByTagName(name)[0];return el?el.textContent:(fallback===undefined?'':fallback);}
  function children(node,name){return Array.prototype.filter.call(node.children,function(n){return n.localName===name;});}
  function xmlDocument(value){
    // MusicXML's public DOCTYPE is common; never resolve entities or external subsets.
    if(/<!ENTITY|<!DOCTYPE[^>]*\[/i.test(value))throw new Error('不支持包含自定义实体的曲谱');
    var doc=new DOMParser().parseFromString(value.replace(/<!DOCTYPE[^>]*>/gi,''),'application/xml');
    if(doc.getElementsByTagName('parsererror').length)throw new Error('MusicXML 格式错误');
    return doc;
  }
  async function unzip(bytes){
    var view=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),end=-1;
    for(var i=bytes.length-22;i>=Math.max(0,bytes.length-65557);i--)if(view.getUint32(i,true)===0x06054b50){end=i;break;}
    if(end<0)throw new Error('MXL 压缩目录无效');
    var count=view.getUint16(end+10,true),p=view.getUint32(end+16,true),entries={},total=0;
    if(count>128)throw new Error('MXL 内部文件过多');
    for(var n=0;n<count;n++){
      if(p+46>bytes.length||view.getUint32(p,true)!==0x02014b50)throw new Error('MXL 压缩目录损坏');
      var size=view.getUint32(p+24,true),compressed=view.getUint32(p+20,true),nl=view.getUint16(p+28,true),extra=view.getUint16(p+30,true),comment=view.getUint16(p+32,true);
      total+=size;if(size>MAX_XML||total>MAX_XML*2)throw new Error('MXL 解压内容过大，请选择较短曲谱');
      var name=new TextDecoder().decode(bytes.subarray(p+46,p+46+nl));
      entries[name]={size:size,compressed:compressed,method:view.getUint16(p+10,true),flags:view.getUint16(p+8,true),offset:view.getUint32(p+42,true)};p+=46+nl+extra+comment;
    }
    async function extract(name){
      var e=entries[name];if(!e)throw new Error('MXL 缺少乐谱正文');
      var at=e.offset;if(at+30>bytes.length||view.getUint32(at,true)!==0x04034b50||e.flags&1)throw new Error('不支持加密或损坏的 MXL');
      at+=30+view.getUint16(at+26,true)+view.getUint16(at+28,true);
      if(at+e.compressed>bytes.length)throw new Error('MXL 内容被截断');
      var data=bytes.subarray(at,at+e.compressed);
      if(e.method===0){if(data.length!==e.size)throw new Error('MXL 长度不符');return new TextDecoder().decode(data);}
      if(e.method!==8||typeof DecompressionStream==='undefined')throw new Error('当前阅读器不能解压此 MXL，请下载未压缩 MusicXML');
      var reader=new Blob([data]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader(),parts=[],length=0;
      try{for(;;){var part=await reader.read();if(part.done)break;length+=part.value.length;if(length>MAX_XML||length>e.size)throw new Error('MXL 解压超过容量');parts.push(part.value);}}
      catch(error){await reader.cancel().catch(function(){});throw error;}
      if(length!==e.size)throw new Error('MXL 解压长度不符');
      var output=new Uint8Array(length),offset=0;parts.forEach(function(part){output.set(part,offset);offset+=part.length;});return new TextDecoder().decode(output);
    }
    var container=xmlDocument(await extract('META-INF/container.xml')),files=container.getElementsByTagName('rootfile');
    if(!files.length)throw new Error('MXL 未指定正文');
    return extract(files[0].getAttribute('full-path'));
  }
  function musicXml(value){
    var doc=xmlDocument(value),title=text(doc,'work-title')||text(doc,'movement-title')||'在线曲谱';
    if(doc.documentElement.localName!=='score-partwise')throw new Error('当前练习转换支持 score-partwise MusicXML');
    if(doc.getElementsByTagName('*').length>100000)throw new Error('乐谱结构过大，请选择较短曲谱');
    var names={},tracks=[],tempos=[{at:0,us:500000}],count=0,end=0,measureCount=0;
    Array.prototype.forEach.call(doc.getElementsByTagName('score-part'),function(part){names[part.getAttribute('id')]=text(part,'part-name');});
    children(doc.documentElement,'part').forEach(function(part){
      var divisions=1,base=0,shift=0,voices={},ties={};
      var measures=children(part,'measure');measureCount=Math.max(measureCount,measures.length);
      if(measures.length>1000)throw new Error('原谱超过 1000 小节，请选择分段文件');
      measures.forEach(function(measure){
        var cursor=0,extent=0,lastStart=0;
        Array.prototype.forEach.call(measure.children,function(item){
          if(item.localName==='attributes'){
            var d=Number(text(item,'divisions',divisions));if(!(d>0))throw new Error('MusicXML divisions 无效');divisions=d;
            var trans=item.getElementsByTagName('transpose')[0];if(trans)shift=Number(text(trans,'chromatic',0))+12*Number(text(trans,'octave-change',0));
          }else if(item.localName==='backup'||item.localName==='forward'){
            cursor+=(item.localName==='backup'?-1:1)*Number(text(item,'duration',0))*480/divisions;
            if(cursor< -0.01)throw new Error('MusicXML 声部时序无效');extent=Math.max(extent,cursor);
          }else if(item.localName==='direction'){
            var sounds=item.getElementsByTagName('sound');
            for(var si=0;si<sounds.length;si++){var bpm=Number(sounds[si].getAttribute('tempo'));if(bpm>0)tempos.push({at:base+cursor+Number(text(item,'offset',0))*480/divisions,us:60000000/bpm});}
            var metronome=item.getElementsByTagName('metronome')[0];
            if(!sounds.length&&metronome){var unit={whole:4,half:2,quarter:1,eighth:0.5,'16th':0.25}[text(metronome,'beat-unit')],rate=Number(text(metronome,'per-minute'));
              if(unit&&rate>0){var dots=metronome.getElementsByTagName('beat-unit-dot').length;tempos.push({at:base+cursor,us:60000000/(rate*unit*(2-Math.pow(0.5,dots)))});}}
          }else if(item.localName==='note'){
            var voice=text(item,'voice','1'),staff=text(item,'staff','1'),key=staff+':'+voice;
            var track=voices[key];if(!track){track=voices[key]={name:(names[part.getAttribute('id')]||part.getAttribute('id'))+' · 谱表 '+staff+' / 声部 '+voice,notes:[],pedals:[],warnings:[],issues:[]};tracks.push(track);}
            var duration=Number(text(item,'duration',0))*480/divisions,chord=!!item.getElementsByTagName('chord').length,start=chord?lastStart:cursor;
            if(!chord){lastStart=cursor;cursor+=duration;}extent=Math.max(extent,cursor,start+duration);
            if(item.getElementsByTagName('rest').length)return;
            if(item.getElementsByTagName('grace').length||item.getElementsByTagName('ornaments').length||item.getElementsByTagName('unpitched').length){track.issues.push({at:base+start,end:base+start+Math.max(duration,1),reason:'片段包含装饰音、装饰奏法或无固定音高'});return;}
            var pitch=item.getElementsByTagName('pitch')[0];if(!pitch||!(duration>0))throw new Error('MusicXML 音符缺少音高或时长');
            var step={C:0,D:2,E:4,F:5,G:7,A:9,B:11}[text(pitch,'step')],note=(Number(text(pitch,'octave'))+1)*12+step+Number(text(pitch,'alter',0))+shift;
            if(!Number.isInteger(note)||note<0||note>127){track.warnings.push('微分音或超范围音高');return;}
            var tieKey=key+':'+note,tieNodes=children(item,'tie'),stop=tieNodes.some(function(t){return t.getAttribute('type')==='stop';}),begin=tieNodes.some(function(t){return t.getAttribute('type')==='start';});
            var n={at:base+start,end:base+start+duration,note:note,velocity:100,channel:0};
            if(stop){if(!ties[tieKey]||Math.abs(ties[tieKey].end-n.at)>0.01){track.warnings.push('无法匹配的延音线');}else{n=ties[tieKey];n.end=base+start+duration;}delete ties[tieKey];}
            else{if(++count>MAX_NOTES)throw new Error('原谱超过 20000 音，请选择分段文件');track.notes.push(n);}
            if(begin)ties[tieKey]=n;
          }
        });
        base+=extent;end=Math.max(end,base);
      });
      if(Object.keys(ties).length)Object.keys(voices).forEach(function(k){voices[k].warnings.push('未结束的延音线');});
      ['pedal','octave-shift'].forEach(function(tag){if(part.getElementsByTagName(tag).length)Object.keys(voices).forEach(function(k){voices[k].warnings.push('此乐器声部含踏板或八度记号，当前仅供阅读');});});
    });
    tracks.forEach(function(t){t.notes.sort(function(a,b){return a.at-b.at||a.note-b.note;});});
    tempos.sort(function(a,b){return a.at-b.at;});var clean=[];tempos.forEach(function(t){if(clean.length&&clean[clean.length-1].at===t.at)clean.pop();clean.push(t);});
    return {title:title,xml:value,measures:measureCount,ppq:480,tracks:tracks,tempos:clean,endBeat:end/480};
  }
  async function read(bytes,codec,importer){
    if(!bytes.length||bytes.length>MAX_FILE)throw new Error('文件为空或超过 1 MiB');
    var magic=String.fromCharCode.apply(null,bytes.subarray(0,4));
    if(magic==='FSC1')return {format:'fsc',model:codec.parseScore(bytes)};
    if(magic==='MThd'){
      var midi=importer.parse(bytes);
      midi.tracks.slice().forEach(function(track){
        var channels=Array.from(new Set(track.notes.map(function(n){return n.channel;}))).sort(function(a,b){return a-b;});
        if(channels.length>1)channels.forEach(function(channel){midi.tracks.push({name:track.name+' · 通道 '+(channel+1)+(channel===9?'（打击乐）':''),notes:track.notes.filter(function(n){return n.channel===channel;}),pedals:track.pedals.filter(function(p){return p.channel===channel;}),derived:true});});
      });
      return {format:'midi',model:midi};
    }
    var value=bytes[0]===80&&bytes[1]===75?await unzip(bytes):new TextDecoder().decode(bytes);
    if(value.length>MAX_XML)throw new Error('MusicXML 过大');
    return {format:'musicxml',model:musicXml(value)};
  }
  root.ScoreDocument={read:read,musicXml:musicXml,unzip:unzip};
})(typeof globalThis!=='undefined'?globalThis:this);
