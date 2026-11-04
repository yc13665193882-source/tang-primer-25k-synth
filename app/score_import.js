/* SMF 0/1 -> note guidance. No audio playback, no automatic device writes. */
(function(root){
  'use strict';
  // Analyze the exact events that will be uploaded, never a re-quantized copy.
  // A zero-velocity FSC1 event is a rest (the RTL ignores it for guidance).
  function analyze(notes,keymap){
    var capacity={},unmapped={},pitches={},edges=[],cursor=0,peak=0,active=0;
    if(!Array.isArray(keymap)||keymap.some(function(n){return !Number.isInteger(n)||n<0||n>127;}))throw new Error('琴键配置需为0～127的整数');
    keymap.forEach(function(n){capacity[n]=(capacity[n]||0)+1;});
    notes.forEach(function(n){
      var d=Array.isArray(n)?n[0]:n.deltaTicks,p=Array.isArray(n)?n[1]:n.note;
      var v=Array.isArray(n)?n[2]:n.velocity,len=Array.isArray(n)?n[3]:n.durationTicks;
      if(!Number.isSafeInteger(d)||d<0||!Number.isInteger(p)||p<0||p>127||!Number.isInteger(v)||v<0||v>127||!Number.isSafeInteger(len)||len<=0)throw new Error('曲谱事件的刻度、音高、力度或时长非法');
      cursor+=d;if(!Number.isSafeInteger(cursor+len))throw new Error('曲谱累计刻度超出精确范围');
      if(!v)return;
      pitches[p]=true;if(!capacity[p])unmapped[p]=(unmapped[p]||0)+1;
      edges.push([cursor,1,p],[cursor+len,-1,p]);
    });
    // Releases before attacks: adjacent notes of the same pitch do not overlap.
    edges.sort(function(a,b){return a[0]-b[0]||a[1]-b[1];});
    var counts={},maxByPitch={},firstOverlap={};
    edges.forEach(function(e){
      active+=e[1];peak=Math.max(peak,active);
      var n=counts[e[2]]=(counts[e[2]]||0)+e[1];
      maxByPitch[e[2]]=Math.max(maxByPitch[e[2]]||0,n);
      if(n>1&&firstOverlap[e[2]]===undefined)firstOverlap[e[2]]=e[0];
    });
    var conflicts=[],guideConflicts=[];
    Object.keys(maxByPitch).forEach(function(p){
      if(maxByPitch[p]>(capacity[p]||0)&&capacity[p])conflicts.push({note:Number(p),required:maxByPitch[p],available:capacity[p]});
      // FULL02 guidance is a union of pitch masks, not an instance allocator.
      // Extra same-pitch keys cannot make staggered instances distinguishable.
      if(maxByPitch[p]>1)guideConflicts.push({note:Number(p),required:maxByPitch[p],at:firstOverlap[p]});
    });
    return {unmapped:unmapped,pitches:Object.keys(pitches).map(Number),peak:peak,conflicts:conflicts,guideConflicts:guideConflicts,keymap:keymap.slice(),
      playable:!Object.keys(unmapped).length&&peak<=4&&!conflicts.length&&!guideConflicts.length};
  }
  function parse(bytes){
    bytes=new Uint8Array(bytes);if(bytes.length>1048576)throw new Error('文件超过1 MiB');
    var p=0,limit=bytes.length;
    function need(n){if(p+n>limit)throw new Error('MIDI数据被截断');}
    function u8(){need(1);return bytes[p++];}
    function u16(){return u8()*256+u8();}
    function u32(){return u16()*65536+u16();}
    function tag(){return String.fromCharCode(u8(),u8(),u8(),u8());}
    function vlq(){var n=0;for(var i=0;i<4;i++){var b=u8();n=n*128+(b&127);if(!(b&128))return n;}throw new Error('MIDI变长整数超过4字节');}
    if(tag()!=='MThd')throw new Error('只支持FSC1或标准MIDI文件');
    var hlen=u32();if(hlen<6)throw new Error('MIDI头长度错误');need(hlen);
    var format=u16(),count=u16(),ppq=u16();p+=hlen-6;
    if(format>1 || (format===0 && count!==1))throw new Error('只支持SMF格式0/1');
    if(!count || count>256)throw new Error('MIDI轨道数量超出1～256');
    if(!ppq || ppq&32768)throw new Error('不支持SMPTE时间制，请导出PPQ MIDI');
    var tracks=[],tempos=[{at:0,us:500000}],last=0,noteCount=0;
    for(var track=0;track<count;track++){
      limit=bytes.length;if(tag()!=='MTrk')throw new Error('缺少MIDI轨道');
      var length=u32();need(length);limit=p+length;
      var t={name:'轨道'+(track+1),notes:[],pedals:[],percussion:false},at=0,running=0,active={},ended=false;
      while(p<limit){
        at+=vlq();last=Math.max(last,at);var s=u8();
        if(s<128){if(!running)throw new Error('MIDI缺少运行状态');p--;s=running;}
        else if(s<240)running=s;else running=0;
        if(s===255){
          var kind=u8(),len=vlq();need(len);
          if(kind===3)t.name=new TextDecoder().decode(bytes.subarray(p,p+len)).slice(0,100);
          if(kind===81){if(len!==3)throw new Error('MIDI速度事件长度错误');var us=bytes[p]*65536+bytes[p+1]*256+bytes[p+2];if(!us)throw new Error('MIDI速度为零');tempos.push({at:at,us:us});}
          if(kind===47){if(len!==0)throw new Error('MIDI结束事件错误');ended=true;p+=len;if(p!==limit)throw new Error('轨道结束后仍有数据');break;}
          p+=len;continue;
        }
        if(s===240 || s===247){var sysex=vlq();need(sysex);p+=sysex;continue;}
        if(s>=240)throw new Error('不支持的MIDI系统事件');
        var hi=s>>4,ch=s&15,a=u8(),b=(hi===12 || hi===13)?0:u8();
        if(a>127 || b>127)throw new Error('MIDI数据字节非法');
        if(hi===11 && [64,66,69].indexOf(a)>=0)t.pedals.push({at:at,channel:ch,control:a,value:b});
        var key=ch+':'+a;
        if(hi===9 && b){
          if(active[key])throw new Error('同轨同通道重叠同音，无法唯一匹配音符结束');
          active[key]={at:at,note:a,velocity:b,channel:ch};if(ch===9)t.percussion=true;
        }else if(hi===8 || (hi===9 && !b)){
          if(!active[key])throw new Error('存在没有开始的音符结束');
          var n=active[key];delete active[key];n.end=at;if(n.end<=n.at)throw new Error('存在零时长音符');if(++noteCount>20000)throw new Error('原谱超过20000音，请选择分段文件');t.notes.push(n);
        }
      }
      if(!ended || Object.keys(active).length)throw new Error('轨道未完整结束或存在悬挂音符');
      t.notes.sort(function(a,b){return a.at-b.at || a.note-b.note;});tracks.push(t);
    }
    if(p!==bytes.length)throw new Error('MIDI文件末尾有额外数据');
    tempos.sort(function(a,b){return a.at-b.at;});
    var clean=[];tempos.forEach(function(t){if(clean.length && clean[clean.length-1].at===t.at)clean.pop();clean.push(t);});
    return {format:format,ppq:ppq,tracks:tracks,tempos:clean,endBeat:last/ppq};
  }
  function preview(midi,options,codec){
    var ti=Number(options.track),start=Number(options.start),end=Number(options.end),shift=Number(options.transpose||0);
    if(!Number.isInteger(ti)||!midi.tracks[ti])throw new Error('请选择一个轨道');
    if(!Number.isFinite(start)||!Number.isFinite(end)||start<0||end<=start)throw new Error('片段终点必须大于起点，起点≥0');
    if(!Number.isInteger(shift)||shift < -48 || shift>48)throw new Error('移调需为-48～48半音整数');
    var track=midi.tracks[ti],lo=start*midi.ppq,hi=end*midi.ppq,tempo=500000;
    if(track.warnings&&track.warnings.length)throw new Error('此声部仅供阅读：'+Array.from(new Set(track.warnings)).join('；'));
    if(track.issues){var issues=track.issues.filter(function(issue){return issue.at<hi&&issue.end>lo;});if(issues.length)throw new Error(issues[0].reason+'，请选择其他片段');}
    midi.tempos.forEach(function(t){if(t.at<=lo)tempo=t.us;});
    if(midi.tempos.some(function(t){return t.at>lo && t.at<hi && t.us!==tempo;}))throw new Error('片段内有变速；请另选恒定速度片段');
    // Pedal state before the slice also matters; no hidden sustain shortening.
    var pedalState={};track.pedals.forEach(function(e){if(e.at<=lo)pedalState[e.channel+':'+e.control]=e.value;});
    if(Object.keys(pedalState).some(function(k){return pedalState[k]>=64;}) || track.pedals.some(function(e){return e.at>lo&&e.at<hi&&e.value>=64;}))throw new Error('片段使用延音/保持踏板，FSC1无法准确表示');
    var bpm=Math.round(60000000/tempo),ppq=480,notes=[],cursor=0,clipped=0;
    track.notes.filter(function(n){return n.at<hi&&n.end>lo;}).forEach(function(n){
      if(n.channel===9)throw new Error('片段包含打击乐通道，不能按音高映射八键');
      var pitch=n.note+shift;if(pitch<0||pitch>127)throw new Error('移调后超出MIDI音高0～127');
      var a=Math.round((Math.max(lo,n.at)-lo)/midi.ppq*ppq),z=Math.round((Math.min(hi,n.end)-lo)/midi.ppq*ppq);
      if(z<=a)throw new Error('片段含短于一个输出刻度的音符');
      if(n.at<lo||n.end>hi)clipped++;
      notes.push({deltaTicks:a-cursor,note:pitch,velocity:n.velocity,durationTicks:z-a});cursor=a;
    });
    if(!notes.length)throw new Error('所选片段没有音符');
    var name=options.name||track.name;
    var bytes=codec.buildScoreContainer({name:name,tempoBpm:bpm,ticksPerBeat:ppq,notes:notes,maxEvents:512,maxBytes:4096});
    return Object.assign(analyze(notes,options.keymap||[]),{bytes:bytes,name:name,tempo:bpm,sourceTempo:60000000/tempo,ppq:ppq,notes:notes,clipped:clipped,
      track:ti,start:start,end:end,transpose:shift});
  }
  root.ScoreImport={parse:parse,preview:preview,analyze:analyze};
})(typeof globalThis!=='undefined'?globalThis:this);
