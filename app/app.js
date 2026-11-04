/* App logic for the C-COMM/1 console. Uses app/c_comm.js as the codec.
 *
 * Honesty rules baked into this file:
 *  - the data source is whatever the peer says it is; "simulated" is shown loudly
 *    and simulated recordings are named simulated_*.wav
 *  - parameters the FPGA side has not wired up are shown as PENDING/UNSUPPORTED,
 *    never as applied
 *  - recording holes are padded and counted; a recording with holes is never
 *    reported as complete
 */
'use strict';

var P = CComm;

// ------------------------------------------------------------------ helpers

function $(id) { return document.getElementById(id); }

function nowMs() { return (typeof performance !== 'undefined' ? performance.now() : Date.now()); }

function fmtBytes(n) {
  if (n < 1024) return n + ' B';
  if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' kB';
  return (n / 1024 / 1024).toFixed(2) + ' MB';
}

function hexOf(u8, max) {
  max = max || u8.length;
  var out = [];
  for (var i = 0; i < Math.min(u8.length, max); i++) {
    out.push(u8[i].toString(16).padStart(2, '0'));
  }
  return out.join(' ') + (u8.length > max ? ' …(+' + (u8.length - max) + ')' : '');
}

function download(name, bytes, mime) {
  if(nativeAvailable()){
    if(bytes.byteLength>4500000)throw new Error('文件超过Android单次保存容量，请用浏览器接收并保存长录音；Android建议每段不超过120秒。');
    TangNative.saveFile(name,mime || 'application/octet-stream',bytesBase64(new Uint8Array(bytes)));return;
  }
  var blob = new Blob([bytes], { type: mime || 'application/octet-stream' });
  var url = URL.createObjectURL(blob);
  var a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  setTimeout(function () { URL.revokeObjectURL(url); }, 2000);
}

function stamp() {
  var d = new Date();
  function p(n) { return String(n).padStart(2, '0'); }
  return d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) + '_' +
         p(d.getHours()) + p(d.getMinutes()) + p(d.getSeconds());
}

// -------------------------------------------------------------- transport

// Native adapter presents the same whole-frame interface as WebSocket.
// GATT discovery/subscription and ATT writes live in Android; all CCOMM
// requests, sequence numbers, retries and application semantics stay below.
var nativeSockets = {}, nativeCounter = 0, nativeDownloads = {},nativeNetworkJobs={};
function nativeAvailable() { return typeof TangNative !== 'undefined'; }
function bytesBase64(bytes) {
  var text='';for(var i=0;i<bytes.length;i+=8192)text+=String.fromCharCode.apply(null,bytes.subarray(i,i+8192));
  return btoa(text);
}
function base64Bytes(text) {
  var binary=atob(text),bytes=new Uint8Array(binary.length);
  for(var i=0;i<bytes.length;i++)bytes[i]=binary.charCodeAt(i);return bytes;
}
function NativeBleSocket() {
  if(!nativeAvailable())throw new Error('蓝牙需要安装 Android 控制台。');
  this.id='ble-'+(++nativeCounter);this.readyState=0;this.kind='ble';this.ackTimeoutMs=2000;
  this.bufferedAmount=0;this.tickets={};this.nextTicket=0;nativeSockets[this.id]=this;
  TangNative.bleOpen(this.id);
}
NativeBleSocket.prototype.send=function(bytes) {
  if(this.readyState!==1)throw new Error('蓝牙尚未连接');
  var keys=Object.keys(this.tickets);
  if(keys.length>=8){this.close();throw new Error('蓝牙发送队列已满');}
  var ticket=++this.nextTicket;this.tickets[ticket]=bytes.length;this.bufferedAmount+=bytes.length;
  TangNative.bleSend(this.id,ticket,bytesBase64(bytes));return ticket;
};
NativeBleSocket.prototype.isFramePending=function(ticket){return this.tickets[ticket]!==undefined;};
NativeBleSocket.prototype.close=function(){
  if(this.readyState===3)return;this.readyState=3;this.bufferedAmount=0;this.tickets={};
  delete nativeSockets[this.id];TangNative.bleClose(this.id);if(this.onclose)this.onclose();
};
function CCommNativeEvent(event) {
  if(event.kind==='score-picked'||event.kind==='score-browser-closed'){
    scoreBrowserOpen=false;renderAvailability();
    if(event.kind==='score-picked'){$('onlineUrl').value=event.value;$('onlineLicense').value='许可未知';openScoreImport();fetchOnlineScore();}
    return;
  }
  if(state && state.recordingLibrary && state.recordingLibrary.event(event))return;
  if(event.kind==='network-result'||event.kind==='network-error'){
    var netJob=nativeNetworkJobs[event.ticket];if(netJob){delete nativeNetworkJobs[event.ticket];clearTimeout(netJob.timer);if(event.kind==='network-error')netJob.reject(new Error(event.value));else try{netJob.resolve(JSON.parse(event.value));}catch(e){netJob.reject(e);}}return;
  }
  if(!event.session){
    var job=nativeDownloads[event.ticket];
    if(job && (event.kind==='download' || event.kind==='download-error')){
      delete nativeDownloads[event.ticket];
      if(event.kind==='download')job.resolve(base64Bytes(event.value));else job.reject(new Error(event.value));
    }else if(event.kind==='file-saved' || event.kind==='file-error')log(event.value);
    return;
  }
  var socket=nativeSockets[event.session];if(!socket)return;
  if(event.kind==='progress'){
    if(typeof document!=='undefined' && $('connectionMsg'))$('connectionMsg').textContent=event.value;
    renderHomeState();
  }else if(event.kind==='open'){
    socket.readyState=1;if(socket.onopen)socket.onopen();
  }else if(event.kind==='sent'){
    if(socket.tickets[event.ticket]!==undefined){socket.bufferedAmount-=socket.tickets[event.ticket];delete socket.tickets[event.ticket];}
  }else if(event.kind==='data'){
    if(socket.readyState===1 && socket.onmessage)socket.onmessage({data:base64Bytes(event.value).buffer});
  }else if(event.kind==='error'){
    socket.lastError=event.value;if(socket.onerror)socket.onerror();socket.close();
  }else if(event.kind==='close')socket.close();
}
async function downloadHttps(address){
  if(nativeAvailable())return new Promise(function(resolve,reject){
    var ticket=++nativeCounter;nativeDownloads[ticket]={resolve:resolve,reject:reject};TangNative.downloadHttps(ticket,address);
  });
  var controller=new AbortController(),timedOut=false,reader;
  var timer=setTimeout(function(){timedOut=true;controller.abort();},30000);
  try{
    var response=await fetch(address,{signal:controller.signal});
    if(!response.ok)throw new Error('下载失败：HTTP '+response.status);
    if(Number(response.headers.get('content-length'))>1048576)throw new Error('曲谱文件超过1 MiB');
    if(!response.body || !response.body.getReader)throw new Error('当前浏览器不支持分段下载，请使用Android端或导入本地文件');
    reader=response.body.getReader();var chunks=[],total=0;
    for(;;){
      var part=await reader.read();if(part.done)break;
      total+=part.value.byteLength;
      if(total>1048576)throw new Error('曲谱文件超过1 MiB');
      chunks.push(part.value);
    }
    var bytes=new Uint8Array(total),offset=0;
    chunks.forEach(function(chunk){bytes.set(chunk,offset);offset+=chunk.byteLength;});return bytes;
  }catch(error){
    controller.abort();if(reader)reader.cancel().catch(function(){});
    throw timedOut?new Error('下载超时，请检查互联网连接后重试'):error;
  }finally{clearTimeout(timer);}
}

/** One framed link over a WebSocket (bridge now, ESP32 later). */
function Link() {
  this.ws = null;
  this.parser = new P.FrameParser();
  this.seq = 0;
  this.pending = {};          // seq -> {type, timer, retries, label, onAck}
  this.txBytes = 0;
  this.rxBytes = 0;
  this.txFrames = 0;
  this.rxFrames = 0;
  this.retries = 0;
  this.handlers = {};         // type -> [fn]
  this.textHandlers = [];
}

Link.prototype.on = function (type, fn) {
  (this.handlers[type] = this.handlers[type] || []).push(fn);
};

Link.prototype.onText = function (fn) { this.textHandlers.push(fn); };

Link.prototype.connect = function (url) {
  var self = this;
  self.close();
  self.parser = new P.FrameParser();
  return new Promise(function (resolve, reject) {
    var ws;
    try { ws = url==='ble://instrument' ? new NativeBleSocket() : new WebSocket(url); } catch (e) { reject(e); return; }
    // UART's 50ms window belongs inside the ESP proxy. Phone Wi-Fi includes
    // radio/browser scheduling and must not exhaust retries before that reply.
    if(url!=='ble://instrument')ws.ackTimeoutMs=1200;
    self.ws = ws;
    ws.binaryType = 'arraybuffer';
    var settled = false;
    ws.onopen = function () {
      if (self.ws !== ws) { settled = true; reject(new Error('连接已被替换')); return; }
      settled = true; resolve();
    };
    ws.onerror = function () {
      if (!settled) { settled = true; reject(new Error(ws.lastError || ('连接失败：' + url))); }
      else if (self.ws === ws) { log('链路错误'); }
    };
    ws.onclose = function () {
      var current = self.ws === ws;
      if (current) { self.ws = null; self._cancelPending(); }
      if (!settled) { settled = true; reject(new Error('连接被关闭')); }
      else if (current) { log('链路已断开'); setLink(false, '已断开'); }
    };
    ws.onmessage = function (ev) {
      if (self.ws !== ws) return;
      if (typeof ev.data === 'string') { self._text(ev.data); return; }
      self._binary(new Uint8Array(ev.data));
    };
  });
};

Link.prototype.close = function () {
  var ws = this.ws;
  this.ws = null;
  this._cancelPending();
  if (ws) { try { ws.close(); } catch (e) { /* ignore */ } }
  // Our close detaches the socket first, so its late onclose is deliberately
  // ignored. The current UI still needs one immediate disconnect notification.
  if (ws && typeof setLink === 'function') setLink(false, '已断开');
};

Link.prototype._cancelPending = function () {
  var pending = this.pending;
  this.pending = {};
  Object.keys(pending).forEach(function (seq) {
    var entry = pending[seq];
    clearTimeout(entry.timer);
    if (entry.waitTimer) clearTimeout(entry.waitTimer);
    if (entry.onAck) entry.onAck(null, 'DISCONNECTED');
  });
};

// Stop a locally canceled operation from retransmitting after its abort.
// Already transmitted bytes keep their wire order; late replies are ignored.
Link.prototype.cancelRequest = function (seq) {
  var entry=this.pending[seq];
  if(!entry)return;
  clearTimeout(entry.timer);if(entry.waitTimer)clearTimeout(entry.waitTimer);
  delete this.pending[seq];
};

Link.prototype.connected = function () { return !!this.ws && this.ws.readyState === 1; };

Link.prototype._text = function (raw) {
  var msg;
  try { msg = JSON.parse(raw); } catch (e) { log('非 JSON 文本帧：' + raw.slice(0, 80)); return; }
  for (var i = 0; i < this.textHandlers.length; i++) this.textHandlers[i](msg);
};

Link.prototype._binary = function (u8) {
  this.rxBytes += u8.length;
  var frames = this.parser.feed(u8);
  for (var i = 0; i < frames.length; i++) {
    var f = frames[i];
    this.rxFrames++;
    if (f.type_id === P.T.ACK) {
      var a = P.parseAck(f.payload);
      var request = this.pending[a.acked_seq];
      if (!request || !request.responseType || a.status !== P.AckStatus.OK) this._settle(a.acked_seq, a.status, true);
    } else if (f.type_id === P.T.NACK) {
      log('收到 NACK：' + hexOf(f.payload));
      var nack = P.parseAck(f.payload);
      this._settle(nack.acked_seq, nack.status, false);
    }
    var query = this.pending[f.seq];
    if (query && query.responseType === f.type_id &&
        (f.type_id !== P.T.PARAM_RSP || (f.payload.length >= 6 && f.payload[0] === query.payload[0])) &&
        (f.type_id !== P.T.CHALLENGE_RSP || (f.payload.length===16 && f.payload[0]<=7))) {
      f.requestType=query.type;
      this._settle(f.seq, f.type_id === P.T.PARAM_RSP ? f.payload[1] : f.type_id === P.T.CHALLENGE_RSP ? f.payload[0] : P.AckStatus.OK, false);
    }
    var hs = this.handlers[f.type_id] || [];
    for (var j = 0; j < hs.length; j++) {
      try { hs[j](f); } catch (error) { log('无法解析 ' + P.TYPE_NAMES[f.type_id] + '：' + error.message); }
    }
    if (!hs.length) logFrame(f, '未处理');
  }
  if (typeof renderLinkCounters === 'function') renderLinkCounters(this);
};

Link.prototype._settle = function (ackedSeq, status, acked) {
  var entry = this.pending[ackedSeq];
  if (!entry) return;
  clearTimeout(entry.timer);
  if (entry.waitTimer) clearTimeout(entry.waitTimer);
  delete this.pending[ackedSeq];
  var name = P.ACK_STATUS_NAME[status] || ('0x' + status.toString(16));
  if (entry.onAck) entry.onAck(status, name);
  log((acked ? 'ACK' : '回应') + ' seq=' + ackedSeq + ' ' + entry.label + ' → ' + name);
};

Link.prototype.nextSeq = function () {
  var s = this.seq & 0xFFFF;
  this.seq = (this.seq + 1) & 0xFFFF;
  return s;
};

/** Fire and forget. */
Link.prototype.send = function (type, payload, label) {
  if (!this.connected()) { log('未连接，丢弃：' + (label || P.TYPE_NAMES[type])); return false; }
  var seq = this.nextSeq();
  var bytes = P.encodeFrame(type, seq, payload, false);
  try { this.ws.send(bytes); } catch(error) { log('发送失败：'+error.message); this.close(); return false; }
  this.txBytes += bytes.length;
  this.txFrames++;
  logFrame({ type_id: type, type_name: P.TYPE_NAMES[type] || type, seq: seq, payload: payload || new Uint8Array(0) }, '发送', true);
  if (typeof renderLinkCounters === 'function') renderLinkCounters(this);
  return true;
};

/** Send with ACK tracking and bounded retries.
 *
 *  U1 §3: the retry timeout is measured from the moment a frame actually
 *  finished going out, not from when it was queued. `_armTimer` defers the
 *  arming while the socket is still buffering, so a stalled send never burns
 *  the retry budget before a single byte has left the browser.
 */
Link.prototype.sendReliable = function (type, payload, label, onAck) {
  var self = this;
  if (!this.connected()) { log('未连接，丢弃：' + (label || P.TYPE_NAMES[type])); return false; }
  if(type!==P.T.CHALLENGE_GET && typeof link!=='undefined' && this===link && typeof stopChallengeCollection==='function') stopChallengeCollection('控制操作优先，等待重新同步');
  var seq = this.nextSeq();
  var responseTypes = {};
  responseTypes[P.T.PARAM_GET] = P.T.PARAM_RSP;
  responseTypes[P.T.KEYMAP_GET] = P.T.KEYMAP_RSP;
  responseTypes[P.T.STATUS_REQ] = P.T.STATUS;
  responseTypes[P.T.STATS_REQ] = P.T.STATS_RSP;
  responseTypes[P.T.PING] = P.T.PONG;
  responseTypes[P.T.CHALLENGE_GET] = P.T.CHALLENGE_RSP;
  var responseType = responseTypes[type];
  var bytes = P.encodeFrame(type, seq, payload, !responseType);
  var txTicket;
  try { txTicket=this.ws.send(bytes); } catch(error) { log('发送失败：'+error.message); this.close(); if(onAck)onAck(null,'DISCONNECTED'); return false; }
  this.txBytes += bytes.length;
  this.txFrames++;
  logFrame({ type_id: type, type_name: P.TYPE_NAMES[type] || type, seq: seq, payload: payload || new Uint8Array(0) }, '发送*', true);
  var entry = { type: type, retries: 0, label: label || P.TYPE_NAMES[type], onAck: onAck,
    responseType: responseType, payload: payload || new Uint8Array(0),txTicket:txTicket };
  this.pending[seq] = entry;
  this._armTimer(seq, bytes, entry);
  if (typeof renderLinkCounters === 'function') renderLinkCounters(this);
  return true;
};

/** Arm the ACK timeout only once the frame has actually finished sending. */
Link.prototype._armTimer = function (seq, bytes, entry) {
  var self = this;
  function armed() {
    if (!self.pending[seq]) return;
    if (self.ws && (self.ws.isFramePending ? self.ws.isFramePending(entry.txTicket) : self.ws.bufferedAmount)) {
      entry.waitTimer = setTimeout(armed, 5);
      return;
    }
    entry.sentAt = nowMs();
    entry.waitTimer = null;
    entry.timer = setTimeout(function () { self._timeout(seq, bytes); }, self.ws && self.ws.ackTimeoutMs || P.ACK_TIMEOUT_MS);
  }
  armed();
};

Link.prototype._timeout = function (seq, bytes) {
  var entry = this.pending[seq];
  if (!entry) return;
  if (entry.retries >= P.ACK_RETRIES) {
    delete this.pending[seq];
    log('超时未收到设备回应：' + entry.label + '（已重发 ' + entry.retries + ' 次）');
    if (entry.onAck) entry.onAck(null, 'TIMEOUT');
    return;
  }
  entry.retries++;
  this.retries++;
  if (this.connected()) {
    try { entry.txTicket=this.ws.send(bytes); } catch(error) { log('重发失败：'+error.message); this.close(); return; }
    this.txBytes += bytes.length;
    this.txFrames++;
    log('重发 seq=' + seq + ' ' + entry.label + ' 第 ' + entry.retries + ' 次');
    if (typeof renderLinkCounters === 'function') renderLinkCounters(this);
  }
  // The next timeout window starts when this re-send finishes, not now.
  this._armTimer(seq, bytes, entry);
};

// -------------------------------------------------------------- app state

var link = new Link();
var state = {
  source: null,        // 'simulated' | 'hardware' | null
  device: null,
  protoVer: null,
  rec: new P.AudioAssembler(),
  recState: null, recRequestSeq: null,
  keymap: [60, 62, 64, 65, 67, 69, 71, 72],
  keymapJob: null,
  params: {},          // id -> {value, state}
  paramJob: null, paramScan: null,
  lb: { frames: 0, bytes: 0, seqs: new P.SeqTracker(), t0: null, t1: null, lost: 0 },
  scoreBytes: null,
  scoreControlBusy: false,
  pingSent: null,
  // U1 §4 device capacity from STATUS TLV 8..11. null = the device did NOT
  // report it; the App then says "未知" instead of assuming the old大 limits.
  cap: { max_score_bytes: null, max_score_events: null,
         max_delay_samples: null, supported_timbres: null },
  capKnown: false,
  capSeen: false,
  fpgaCaps: null, fpgaOnline: null, recordingReady: null, connecting: false, uploading: false, uploadJob: null,
  helloSeq:null,helloRequestedAt:0,statusSeq:null,statusRequestedAt:0,
  preset: {id:null,revision:null,busy:false,error:null,job:null,readAt:0},
  challenge: {snapshot:null,job:null,stale:true,message:'等待完整快照',receivedAt:0,nextAt:0,timer:null,locked:false},
  activeTab: 'status', recordingRequested:false,
  pingTimer: null, pingSeq: null
};

// POST03 telemetry never owns a send queue: one current page, or nothing.
function challengeLocked(){return featureReady(32) && state.challenge.locked;}
function recordingActive(){return state.recordingRequested || state.recState===P.RecState.RECORDING || state.recState===P.RecState.OVERFLOW;}
var recCapture=null,recFinishTimer=null;
function finishRecording(interrupted){
  if(!recCapture||recCapture.phase==='saving')return;
  if(recCapture.phase==='preparing'){recCapture.cancelled=true;return;}
  var capture=recCapture,assembler=state.rec;
  clearTimeout(recFinishTimer);recFinishTimer=null;capture.phase='saving';
  assembler.flush();state.recSaved=true;updateRecStats();renderAvailability();
  if(interrupted)$('recState').textContent='录音连接或确认中断，正在保存收到的部分；请重新连接后读取状态。';
  var saving=state.recordingLibrary?state.recordingLibrary.finish(assembler,!!interrupted):Promise.resolve();
  Promise.resolve(saving).catch(function(e){log('录音保存：'+e.message);}).finally(function(){
    if(recCapture!==capture)return;
    recCapture=null;renderAvailability();if(state.scoreLibrary)state.scoreLibrary.resumeReading();
  });
}
function settleRecording(){
  if(!recCapture||recCapture.phase==='saving'||recCapture.phase==='preparing'||recCapture.phase==='starting')return;
  recCapture.phase='stopping';if(!recCapture.stopAt)recCapture.stopAt=nowMs();
  var capture=recCapture;
  clearTimeout(recFinishTimer);recFinishTimer=setTimeout(function(){if(recCapture===capture)finishRecording(nowMs()-capture.stopAt>=2000);},Math.max(0,Math.min(400,2000-(nowMs()-capture.stopAt))));
}
function telemetryBusy(){return !!state.factoryJob || !!state.practiceJob || recordingActive() || state.uploading || state.scoreControlBusy || state.keymapJob || state.paramJob || state.paramScan || state.preset.job || Object.keys(link.pending).length>0;}
function presetName(id){
  var entry=typeof CcPresetCatalog!=='undefined' && CcPresetCatalog.presets.find(function(item){return item.id===id;});
  return id===255 ? '自定义' : entry ? entry.name : '未同步';
}
function presetControlBusy(){return !!(state.preset.job && !state.preset.job.background);}
function preemptPresetPoll(){
  var job=state.preset.job;
  if(job && job.background){link.cancelRequest(job.seq);state.preset.job=null;}
}
function renderPresets(){
  if(!$('presetCards'))return;
  var preset=state.preset,ready=featureReady(16),working=presetControlBusy();
  var buttons=$('presetCards').getElementsByTagName('button');
  Array.prototype.forEach.call(buttons,function(button){
    var selected=ready && preset.id===Number(button.dataset.preset);
    button.setAttribute('aria-pressed',String(selected));
    button.disabled=!ready || working || !!state.practiceJob || !!(state.paramJob || state.paramScan);
    button.className='preset-card'+(selected?' selected':'');
    button.children[2].textContent=selected?'已生效':working && preset.job.id===Number(button.dataset.preset)?'正在应用…':'选择预设';
  });
  $('btnPresetRefresh').disabled=!ready || working || !!(state.paramJob || state.paramScan);
  $('presetBadge').textContent=working ? (preset.job.phase==='write'?'正在应用':'正在回读') : preset.busy?'设备忙':preset.error?'未确认':presetName(preset.id);
  $('presetBadge').className='state-badge'+(preset.error?' error':'');
  $('presetStatus').textContent=!ready ? (!link.connected()?'连接支持预设的设备后，读取实际音色。':state.fpgaOnline===false?'手机已连接ESP，FPGA尚未连通；正在等待恢复，可点重新握手。':state.fpgaCaps===null?'正在同步设备能力与状态…':'当前固件未声明预设能力，高级参数仍按实际支持情况开放。')
    : working ? (preset.job.phase==='write'?'等待设备应用整套预设…':'正在回读场景、配置版本与应用状态…')
    : preset.error || (preset.busy?'设备正在应用预设，请稍后读取。':preset.id===null?'等待读取当前预设。':presetName(preset.id)+' · '+(preset.id===255?'已使用高级自定义参数':'已生效')+' · 配置版本 '+preset.revision);
}
function finishPresetFailure(job,message){
  if(state.preset.job!==job)return;
  state.preset.job=null;state.preset.error=message;state.preset.readAt=nowMs();renderAvailability();renderParams();
}
function readPresetState(expected,background){
  if(!background)preemptPresetPoll();
  if(!featureReady(16) || state.preset.job || state.paramJob || state.paramScan)return;
  var job={phase:'read',id:expected,background:!!background,ids:[0x27,0x28,0x29],index:0,values:{}};
  state.preset.job=job;state.preset.error=null;nextPresetRead(job);renderAvailability();
}
function nextPresetRead(job){
  if(state.preset.job!==job)return;
  var id=job.ids[job.index];job.seq=link.seq&65535;
  if(!link.sendReliable(P.T.PARAM_GET,P.packParamGet(id),'读取预设状态',function(status,name){
    if(status!==P.AckStatus.OK)finishPresetFailure(job,'预设回读未确认：'+resultLabel(status,name));
  }))finishPresetFailure(job,'预设回读未确认：连接已断开');
}
function handlePresetReadback(frame,result){
  var job=state.preset.job;
  if(!job || job.phase!=='read' || job.seq!==frame.seq || job.ids[job.index]!==result.id)return;
  if(result.state!==P.AckStatus.OK){finishPresetFailure(job,'预设回读失败：'+resultLabel(result.state));return;}
  job.values[result.id]=result.value;job.index++;
  if(job.index<job.ids.length){nextPresetRead(job);return;}
  var scene=job.values[0x27],revision=job.values[0x28],status=job.values[0x29];
  if(!((scene>=0 && scene<=4)||scene===255) || revision>65535 || status>131071 || (status&255)!==scene){
    finishPresetFailure(job,'场景与状态回读不一致，请重新读取。');return;
  }
  state.preset.busy=!!(status&65536);
  if(state.preset.busy){finishPresetFailure(job,'设备忙，预设仍在应用；请稍后读取。');return;}
  state.preset.id=scene;state.preset.revision=revision;state.preset.readAt=nowMs();state.preset.job=null;
  var code=(status>>>8)&255;
  state.preset.error=code?'最近预设未完成：'+resultLabel(code):job.id!==undefined && scene!==job.id?'设备当前为'+presetName(scene)+'，与所选预设不同；请核实板载操作。':null;
  renderAvailability();renderParams();
}
function applyPreset(id){
  if(state.factoryJob||state.practiceJob)return;
  preemptPresetPoll();
  if(!Number.isInteger(id)||id<0||id>4 || !featureReady(16) || state.preset.job || state.paramJob || state.paramScan)return;
  var job={phase:'write',id:id};state.preset.job=job;state.preset.error=null;renderAvailability();renderParams();
  if(!link.sendReliable(P.T.PARAM_SET,P.packParamSet(0x27,id),'选择'+presetName(id),function(status,name){
    if(state.preset.job!==job)return;
    if(status!==P.AckStatus.OK){finishPresetFailure(job,'预设未应用：'+resultLabel(status,name)+'；上次回读为'+presetName(state.preset.id)+'。');return;}
    state.preset.job=null;
    [5,32,33,34,35,36,37,38].forEach(function(pid){delete state.params[pid];});
    readPresetState(id);
  }))finishPresetFailure(job,'预设未应用：连接已断开');
}
function stopChallengeCollection(message){
  if(typeof state==='undefined' || !state)return;
  var challenge=state.challenge,job=challenge.job;
  if(job){link.cancelRequest(job.seq);clearTimeout(job.timer);challenge.job=null;}
  challenge.stale=true;challenge.message=message;challenge.nextAt=Math.max(challenge.nextAt,nowMs()+1200);
  renderChallenge();
}
function scheduleTelemetry(){
  if(state.challenge.timer!==null)return;
  state.challenge.timer=setTimeout(function(){state.challenge.timer=null;pollTelemetry();},250);
}
function pollTelemetry(){
  if(!link.connected())return;
  var c=state.challenge;
  if(c.snapshot && nowMs()-c.receivedAt>2500 && !c.stale){c.stale=true;c.message='成绩同步已过期，保留上次数据';renderChallenge();}
  if(!telemetryBusy() && !c.job && !(typeof document.hidden==='boolean' && document.hidden)){
    if(state.fpgaCaps===null && (!state.helloRequestedAt || nowMs()-state.helloRequestedAt>=2000))sendDeviceHello();
    else if(!state.statusRequestedAt || nowMs()-state.statusRequestedAt>=(state.fpgaOnline===false?2000:5000))requestDeviceStatus();
    else if(featureReady(64) && (!state.holdReadAt || nowMs()-state.holdReadAt>1500))readKeyHold();
    else if(featureReady(16) && (!state.preset.readAt || nowMs()-state.preset.readAt>4000))readPresetState(undefined,true);
    else if(featureReady(32) && nowMs()>=c.nextAt)requestChallengeSnapshot();
  }
  scheduleTelemetry();
}
function requestChallengeSnapshot(){
  if(!featureReady(32) || state.challenge.job || telemetryBusy() || typeof CChallenge==='undefined')return false;
  var job={pages:[],page:0,token:0,seq:null,timer:null};state.challenge.job=job;
  sendChallengePage(job);return true;
}
function sendChallengePage(job){
  if(state.challenge.job!==job)return;
  if(!featureReady(32) || telemetryBusy()){stopChallengeCollection('控制或录音优先，等待重新同步');return;}
  job.seq=link.seq&65535;
  if(!link.sendReliable(P.T.CHALLENGE_GET,CChallenge.query(job.page===0?0:1,job.page,job.token),'挑战成绩 '+(job.page+1)+'/5',function(status,name){
    if(state.challenge.job===job && status!==P.AckStatus.OK)stopChallengeCollection('成绩未同步完成：'+resultLabel(status,name)+'；保留上次数据');
  }))stopChallengeCollection('连接已断开，成绩未同步');
}
link.on(P.T.CHALLENGE_RSP,function(frame){
  var c=state.challenge,job=c.job;if(!job || job.seq!==frame.seq)return;
  try{
    var page=CChallenge.response(frame.payload);
    if(page.status!==0 || page.page!==job.page || (job.page>0 && page.token!==job.token))throw new Error('页码或快照标识不一致');
    job.token=page.token;job.pages.push(frame.payload.slice());job.page++;
    if(job.page===5){
      var snapshot=CChallenge.collectSummary(job.pages);c.snapshot=snapshot;c.job=null;c.receivedAt=nowMs();c.stale=false;c.message='已同步设备成绩';c.nextAt=nowMs()+1200;
      c.locked=snapshot.phase>=1 && snapshot.phase<=4;renderAvailability();renderParams();
    }else job.timer=setTimeout(function(){sendChallengePage(job);},25);
  }catch(error){stopChallengeCollection('成绩数据无效：'+error.message+'；保留上次数据');}
});
function renderChallenge(){
  if(!$('challengePhase'))return;
  var c=state.challenge,snapshot=c.snapshot,ready=featureReady(32);
  $('challengeSync').textContent=!ready?(!link.connected()?'连接后同步挑战，设备本地演奏继续。':'当前固件未声明挑战能力，可使用下方演奏指引。')
    :(recordingActive()?'录音期间暂停成绩同步':c.message)+(c.stale?' · 未同步':'');
  $('challengeSync').className='note'+(c.stale?' pendingCol':'');
  if(!snapshot){$('challengePhase').textContent='等待设备';return;}
  var phases=['待开始','预检中','倒数 '+snapshot.reason+' 拍','挑战中','已暂停','已结束','无法开始'];
  $('challengePhase').textContent=phases[snapshot.phase];
  $('challengeScore').textContent=String(snapshot.score).padStart(6,'0');
  var reasons={1:'八键音高重复，请停止后修改键位',2:'曲谱包含未映射或歧义音高',3:'同轨音符重叠，请调整曲谱',4:'同时演奏超过四音，请调整曲谱',5:'曲谱没有可挑战的音符'};
  $('challengeGrade').textContent=snapshot.phase===6?(reasons[snapshot.reason]||'设备拒绝开始，原因码 '+snapshot.reason)
    :snapshot.phase===2?'准备 · '+snapshot.reason:snapshot.phase===4?'时钟已冻结':snapshot.phase===5?'本局完成':(['等待起音','准确','良好','漏按','错键'][snapshot.lastGrade]);
  $('challengeCombo').textContent=snapshot.combo+' / '+snapshot.maxCombo;
  $('challengeHits').textContent=snapshot.perfect+' / '+snapshot.good;
  $('challengeMisses').textContent=snapshot.miss+' / '+snapshot.wrong;
  $('challengeProgress').textContent=(snapshot.perfect+snapshot.good+snapshot.miss)+' / '+snapshot.total;
  $('challengeSession').textContent='#'+snapshot.session+(snapshot.pausedEver?' · 曾暂停':' · 未暂停');
  $('challengeDensity').className=snapshot.densityWarning?'note density-note':'note hidden';
  $('challengeLock').textContent=challengeLocked()?'本局已锁定键位、曲谱、速度与去抖。预设与音量可继续调节。':'开始后锁定键位、曲谱、速度与去抖；预设和音量仍可调节。';
}
function initPost03(){
  if(typeof CcPresetCatalog!=='undefined')CcPresetCatalog.presets.forEach(function(preset){
    var button=document.createElement('button');button.dataset.preset=preset.id;button.className='preset-card';button.setAttribute('aria-pressed','false');
    var name=document.createElement('strong');name.textContent=preset.name;button.appendChild(name);
    var descriptions=['清晰明亮，适合旋律练习','饱满持续，适合和弦','宽阔空间，尾音自然延伸','叠音流动，长音更有层次','短促回声，突出节奏变化'];
    var description=document.createElement('span');description.textContent=descriptions[preset.id]||preset.description;button.appendChild(description);
    var status=document.createElement('small');status.textContent='选择预设';button.appendChild(status);
    button.addEventListener('click',function(){applyPreset(preset.id);});$('presetCards').appendChild(button);
  });
  $('btnPresetRefresh').addEventListener('click',function(){readPresetState();});
}

function log(msg) {
  var el = $('log');
  var line = '[' + new Date().toLocaleTimeString() + '] ' + msg;
  el.textContent += line + '\n';
  var lines = el.textContent.split('\n');
  if (lines.length > 800) el.textContent = lines.slice(lines.length - 600).join('\n');
  el.scrollTop = el.scrollHeight;
}

function logFrame(f, tag, skipAudioCheck) {
  if (f.type_id === P.T.AUDIO_DATA && !$('logAudio').checked) return;
  var line = tag + ' ' + (f.type_name || P.TYPE_NAMES[f.type_id]) + ' seq=' + f.seq +
             ' len=' + (f.payload ? f.payload.length : 0);
  if ($('logHex').checked && f.payload && f.payload.length) line += ' | ' + hexOf(f.payload, 32);
  log(line);
}

function setLink(up, text) {
  if(!up && recCapture)finishRecording(true);
  $('linkDot').className = 'dot ' + (up ? 'on' : 'off');
  $('linkText').textContent = text;
  state.connectionSummary=text;
  $('btnConnect').textContent = up ? '设备' : '连接乐器';
  $('btnConnect').disabled = false;
  state.connecting = false;
  if (!up) resetDeviceStatus();
  renderAvailability();
  renderParams();
}

function resetDeviceStatus() {
  stopChallengeCollection('连接已断开，成绩未同步');
  clearTimeout(state.challenge.timer);state.challenge.timer=null;
  state.challenge.locked=false;state.preset.job=null;state.preset.id=null;state.preset.revision=null;state.preset.error=null;state.preset.busy=false;
  state.preset.readAt=0;state.helloSeq=null;state.helloRequestedAt=0;state.statusSeq=null;state.statusRequestedAt=0;
  state.recState=null;state.recRequestSeq=null;state.recordingRequested=false;
  state.params={};state.paramJob=null;state.paramScan=null;
  state.panelMasterGain=null;
  state.homeGainFeedback=null;
  state.holdReadAt=0;state.holdFeedback=null;
  $('scoreGuideInfo').textContent='演奏指引：尚未读取设备状态。';
  $('statusUpdated').textContent='等待首次查询';
  ['stLocal', 'stFpgaFw', 'stKeymapRev', 'stScore', 'stRec','stVoices','stOscillators','stEngine','stPanelMode','stLocalScore','stPanelField','stMasterGain','stPanelTimbre','stEncoder'].forEach(function (id) {
    $(id).textContent = '未查询';
  });
  $('stDevCrc').textContent = '未查询（点设备统计）';
  $('stEspCrc').textContent = '未回传';
  $('stRtt').textContent = '未测试';
  state.pingSent = null;
  clearTimeout(state.pingTimer);
  $('btnPing').textContent = '测试延迟';
  state.fpgaCaps = null;
  state.fpgaOnline = null;
  state.recordingReady = null;
  state.cap = {max_score_bytes:null,max_score_events:null,max_delay_samples:null,supported_timbres:null};
  state.capKnown = false; state.capSeen = false;
  renderCapacity();
  $('deviceStatusNote').textContent = '点“读取状态”获取FPGA状态；CRC需点“设备统计”。未回传表示设备没有提供该字段，不等于0。本地演奏是否正常请按键试听。';
}

function renderLinkCounters(transport) {
  $('stCrc').textContent = String(transport.parser.stats.crc_error);
  $('stRetry').textContent = String(transport.retries);
  $('stBrowserFrames').textContent = transport.rxFrames + ' / ' + transport.txFrames;
}

function featureReady(bit) {
  if(state.factoryJob)return false;
  if(bit===1 && link.ws && link.ws.kind==='ble')return false;
  if (!link.connected() || state.fpgaOnline === false) return false;
  if (state.fpgaCaps !== null) return (state.fpgaCaps & bit) !== 0;
  return bit === 2 && state.capKnown && state.cap.max_score_bytes > 0 && state.cap.max_score_events > 0;
}

function renderAvailability() {
  var connected = link.connected();
  ['btnPing','btnHello','btnStatus','btnDevStats','btnParamGetAll'].forEach(function(id) {
    $(id).disabled = !connected || !!state.factoryJob || !!state.practiceJob || (id === 'btnPing' && state.pingSent !== null) ||
      (id === 'btnParamGetAll' && !!(state.paramJob || state.paramScan || presetControlBusy()));
  });
  var groups = [
    {bit:4,ids:['btnKeymapGet','btnKeymapSet'],note:'keymapAvailability',name:'远程键位配置'},
    {bit:2,ids:['btnScoreUpload','btnScoreSelect','btnScorePlay','btnScorePause','btnScoreStop','btnScoreAbort'],note:'scoreAvailability',name:'曲谱上传与演奏指引'},
    {bit:1,ids:['btnRecStart','btnRecStop','btnRecReset'],note:'recordAvailability',name:'FPGA音频录音'}
  ];
  groups.forEach(function(group) {
    var ready = featureReady(group.bit);
    group.ids.forEach(function(id) { $(id).disabled = !ready || !!state.practiceJob || ((state.uploading || state.scoreControlBusy) && group.bit === 2) || ((!!state.keymapJob || state.uploading) && group.bit === 4); });
    $(group.note).textContent = !connected ? '连接设备后获取支持情况。本地编辑与文件导出可独立使用。'
      : (ready ? '设备已声明支持' + group.name + '，操作结果以设备回传为准。'
        : (state.fpgaOnline===false?'手机已连接ESP，FPGA尚未连通，恢复后会自动更新。':state.fpgaCaps === null ? '正在等待设备能力信息，请先读取状态或重新握手。'
          : '当前FPGA固件尚未接入' + group.name + '。相应设备操作暂不可用。'));
    if(group.bit===1 && link.ws && link.ws.kind==='ble')$(group.note).textContent='蓝牙用于控制与曲谱。录音回传请切换 Wi-Fi 连接。';
    $(group.note).className = 'feature-note ' + (ready ? 'available' : 'pending');
  });
  $('btnRecStart').disabled=$('btnRecStart').disabled||state.recordingReady===false||!!recCapture||recordingActive()||!!onlineBusy||!!sourceReading||!!scoreBrowserOpen;
  if(link.connected() && state.recordingReady===false && (!link.ws || link.ws.kind!=='ble'))$('recordAvailability').textContent='正在切换到 Wi-Fi 录音模式，请稍候…';
  if($('btnScoreBrowser'))$('btnScoreBrowser').disabled=recordingActive()||!!recCapture||!!onlineBusy||!!sourceReading||!!scoreBrowserOpen;
  $('btnRecClear').disabled=!!recCapture||recordingActive();
  $('btnScoreAbort').disabled = !featureReady(2) || state.scoreControlBusy ||
    (!!state.practiceJob&&!state.uploading) ||
    !!(state.uploadJob && (state.uploadJob.phase==='commit' || state.uploadJob.phase==='aborting'));
  $('btnKeymapDefaults').disabled = !!state.keymapJob || !!state.factoryJob || !!state.practiceJob;
  $('guideSelection').disabled = !featureReady(2) || state.uploading || state.scoreControlBusy || !!state.practiceJob;
  $('keymapRev').disabled = !!state.keymapJob || !!state.factoryJob || !!state.practiceJob;
  $('scoreTempo').disabled=challengeLocked();
  Array.prototype.forEach.call($('keymapGrid').getElementsByTagName('input'),function(input){input.disabled=!!state.keymapJob||!!state.factoryJob||!!state.practiceJob;});
  if(challengeLocked()){
    ['btnKeymapSet','btnKeymapDefaults','keymapRev','btnScoreUpload','btnScoreSelect','guideSelection'].forEach(function(id){$(id).disabled=true;});
    Array.prototype.forEach.call($('keymapGrid').getElementsByTagName('input'),function(input){input.disabled=true;});
    $('keymapAvailability').textContent='本局已锁定键位，请先停止挑战再修改。';
    $('scoreAvailability').textContent='本局已锁定曲谱、速度与去抖；预设和主音量仍可调节。';
  }
  renderPresets();renderChallenge();
  if(connected)scheduleTelemetry();
  else {stopChallengeCollection('设备未连接，成绩未同步');clearTimeout(state.challenge.timer);state.challenge.timer=null;}
  var loopback = connected && state.source === 'simulated';
  ['btnLbApply','btnLbEchoOnce'].forEach(function(id) { $(id).disabled = !loopback; });
  $('loopbackAvailability').textContent = loopback ? '当前是主机仿真，可验证回环数据通路。'
    : '当前板级诊断固件未接入高速回环。状态、延迟与设备统计可在总览页测试。';
  if($('btnFactoryReset'))$('btnFactoryReset').disabled=!connected || state.fpgaOnline!==true || !!state.factoryJob || !!state.practiceJob || recordingActive() || !!recCapture || !!(state.uploading||state.scoreControlBusy||state.keymapJob||state.paramJob||state.paramScan||presetControlBusy());
  renderHomeState();
  if($('btnLibraryPrepare')&&state.practiceJob){$('btnLibraryPrepare').disabled=true;$('btnLibraryPrepare').textContent='正在准备…';}
}

function setSource(src, device) {
  state.source = src;
  state.device = device || null;
  var banner = $('srcBanner');
  if (src === 'simulated') {
    banner.className = 'banner warnBanner';
    banner.innerHTML = '数据源：<b>主机仿真（模拟）</b> — 当前不是真实硬件；' +
      '这里的音频是合成测试音，任何录音结果都带 <code>simulated_</code> 前缀，不能当作整机录音。';
    $('footSrc').textContent = '数据源：模拟';
  } else if (src) {
    // Real silicon: the device names itself ("esp32-c3", or "hardware" from the
    // host bridge). Anything else is shown verbatim but is NOT claimed to be
    // hardware - only "simulated" may never be dressed up as real.
    var label = String(src).replace(/[^A-Za-z0-9._-]/g, '').slice(0, 24);
    var isHw = (src === 'hardware' || src === 'esp32-c3' || src === 'fpga');
    banner.className = isHw ? 'banner okBanner' : 'banner';
    banner.innerHTML = (src === 'hardware')
      ? '数据源：<b>真实硬件链路</b>'
      : ('数据源：<b>' + label + '</b>' + (isHw ? '（真实硬件）' : ''));
    $('footSrc').textContent = '数据源：' + (isHw ? '硬件' : label);
  } else {
    banner.className = 'banner hidden';
    $('footSrc').textContent = '';
  }
  var stName = (src === 'simulated') ? '模拟（主机仿真器）'
    : (src === 'hardware' ? '真实硬件'
      : (src === 'esp32-c3' ? '真实硬件（ESP32-C3）' : (src || '未知')));
  $('stSource').textContent = stName;
  $('stDevice').textContent = device || '—';
  updateRecWarn();
}

function updateRecWarn() {
  var w = $('recWarn');
  if (state.source === 'simulated') {
    w.className = 'warn';
    w.innerHTML = '⚠ 模拟数据源：下面收到的样本来自主机仿真器的合成测试音，' +
      '<b>不是</b> B 模块的真实效果输出，也不会被当作整机录音成果。';
  } else if (state.source === null) {
    w.className = 'warn';
    w.textContent = '未连接：无法判断数据源。';
  } else {
    w.className = 'hidden';
  }
}

// ------------------------------------------------------------- text frames

link.onText(function (m) {
  if(typeof m.recording_ready==='boolean')state.recordingReady=m.recording_ready;
  if (m.type === 'bridge_hello') {
    $('protoName').textContent = m.protocol || 'C-COMM/1';
    $('stProto').textContent = (m.protocol || '?') + ' v' + m.protocol_version;
    $('footVer').textContent = m.protocol_version;
    setSource(m.data_source, m.device);
    if (typeof m.link_up === 'boolean') {
      state.fpgaOnline = m.link_up;
      $('stLocal').textContent = m.link_up ? '已连接' : '未连接';
    }
    renderAvailability();
    log('桥接器握手：' + JSON.stringify(m));
  } else if (m.type === 'stats') {
    $('stBytes').textContent = fmtBytes(m.bridge_rx_bytes) + ' ↓ / ' + fmtBytes(m.bridge_tx_bytes) + ' ↑';
    $('stRate').textContent = m.bridge_rx_kBps + ' kB/s ↓ / ' + m.bridge_tx_kBps + ' kB/s ↑';
    if (typeof m.rx_frames === 'number') {
      $('stFrames').textContent = m.rx_frames + ' / ' + m.tx_frames;
    }
    // ESP UART parser statistics and FPGA receiver statistics are different.
    if (typeof m.crc_errors === 'number') $('stEspCrc').textContent = String(m.crc_errors);
    if (m.device) $('stDevice').textContent = m.device;
    if (m.data_source) setSource(m.data_source, m.device);
    if (typeof m.link_up === 'boolean') {
      state.fpgaOnline = m.link_up;
      $('stLocal').textContent = m.link_up ? '已连接' : '未连接';
    }
    renderAvailability();
  } else {
    log('文本帧：' + JSON.stringify(m).slice(0, 200));
  }
});

// ----------------------------------------------------------- frame handlers

link.on(P.T.PONG, function (f) {
  if (state.pingSent !== null && (state.pingSeq === null || state.pingSeq === f.seq)) {
    $('stRtt').textContent = (nowMs() - state.pingSent).toFixed(1) + ' ms';
    state.pingSent = null;
    clearTimeout(state.pingTimer);
    $('btnPing').disabled = false;
    $('btnPing').textContent = '测试延迟';
  }
  log('PONG payload=' + hexOf(f.payload));
});

link.on(P.T.HELLO_ACK, function (f) {
  if (f.payload.length !== 6 || f.payload[0] !== 1 || f.payload[1] !== P.VER) {
    log('设备能力信息无效，请重新握手'); return;
  }
  var caps = f.payload[4] | (f.payload[5] << 8);
  var requested=state.helloSeq!==null;
  if(state.helloSeq!==null){link.cancelRequest(state.helloSeq);state.helloSeq=null;}
  state.fpgaCaps = caps;
  if(requested && link.connected() && state.fpgaOnline!==true)requestDeviceStatus();
  renderAvailability();
  log('HELLO_ACK 能力位=0x' + caps.toString(16).padStart(4, '0'));
});

link.on(P.T.STATUS, function (f) {
  // U1 §4 TLVs: 8 max_score_bytes, 9 max_score_events, 10 max_delay_samples,
  // 11 supported_timbres. Unknown tags are skipped, never guessed at.
  var tlv = P.parseStatusTlvs(f.payload);
  var fullU1=tlv.tags[P.TLV.FPGA_FW]!==undefined && tlv.tags[P.TLV.FPGA_FW]>=0x0105;
  renderPanelStatus(tlv.tags[P.TLV.PANEL_STATE],fullU1);
  renderEngineStatus(tlv.records.find(function(r){return r.id===P.TLV.ENGINE_STATE;}));
  $('panelHelp').textContent=fullU1
    ? '演奏时：旋钮调弯音，S1/S2减小或增大颤音，短按双键弯音归零。长按双键1秒进出菜单，S1/S2选项目，旋钮修改音色、显示、亮度或音量。读取状态可刷新数值。'
    : '转动编码器调节，短按板载S1或S2切换音量/音色。读取状态可刷新；音色只影响新按下的键，压力片仍控制演奏音量。';
  $('keymapHelp').textContent='写入成功后自动回读核对。按住的键保持原音高，重新按下使用新音高。'+
    (fullU1 ? '同音高琴键仍是独立声部；超过设备声部容量会抢占已有音。开启保持时，再点同一键释放。' : '同音高多键最后松开时结束。')+
    '重连保留，FPGA断电或重新下载后恢复默认。';
  var uiRecord=tlv.records.find(function(r){return r.id===P.TLV.UI_STATE;});
  if(uiRecord && uiRecord.valid && uiRecord.length===4){
    var ui=uiRecord.value>>>0,panel=ui&3,song=(ui>>>4)&3;
    $('stPanelMode').textContent=['演奏','设置','练习'][panel] || '未识别';
    $('stLocalScore').textContent=(['内置曲1','内置曲2','上传曲'][song] || '未识别')+' · '+
      ((ui&128) ? '已暂停' : (ui&64) ? '指引中' : '已停止')+((ui&65536) ? ' · 操作中' : '')+
      (((ui>>>8)&255) ? ' · 最近操作：'+(((ui>>>8)&255)===5 ? '上传曲尚不可用' : resultLabel((ui>>>8)&255)) : '');
    if(panel===2)$('stPanelField').textContent='停止时选曲；S1开始/暂停，S2停止';
    $('panelHelp').textContent='长按双键1秒依次切换演奏、设置、练习。练习：停止时旋钮选曲，S1开始/暂停/继续，S2停止；短按双键停止并将弯音归零。琴键与压力在各模式都能演奏。'+(featureReady(16)?'设置菜单的场景项通过旋钮选择整套预设。':'');
  }else{$('stPanelMode').textContent='当前固件未提供';$('stLocalScore').textContent='当前固件未提供';}
  var fields = tlv.tags;
  var guide=fields[P.TLV.SCORE_GUIDE];
  if(guide===undefined)$('scoreGuideInfo').textContent='演奏指引：当前设备未回传目标。';
  else {
    var keys=[];for(var key=0;key<8;key++)if(guide & (1<<key))keys.push(key+1);
    $('scoreGuideInfo').textContent='目标键：'+(keys.length ? keys.join('、') : '无')+
      '；拍位 '+((guide>>>8)&255)+'/255；进度 '+(guide>>>16)+'（读取状态时的快照）';
  }
  if (Object.prototype.hasOwnProperty.call(fields, P.TLV.LINK_UP)) state.fpgaOnline = fields[P.TLV.LINK_UP] === 1;
  log('STATUS ' + JSON.stringify(fields) +
      (tlv.unknown_tags.length ? '（忽略未知 TLV ' + tlv.unknown_tags.join(',') + '）' : ''));
  var el = $('lbInfo');
  el.textContent = 'STATUS TLV: ' + JSON.stringify(fields, null, 2);
  if (tlv.truncated) el.textContent += '\n★ TLV 记录被截断，后面的字段不可信';

  function has(tag) { return Object.prototype.hasOwnProperty.call(fields, tag); }
  $('stLocal').textContent = has(P.TLV.LINK_UP)
    ? (fields[P.TLV.LINK_UP] === 1 ? '已连接' : (fields[P.TLV.LINK_UP] === 0 ? '未连接' : '未知（' + fields[P.TLV.LINK_UP] + '）'))
    : '未回传';
  var fw = fields[P.TLV.FPGA_FW];
  $('stFpgaFw').textContent = has(P.TLV.FPGA_FW) ? ((fw >>> 8) & 255) + '.' + (fw & 255) : '未回传';
  $('stKeymapRev').textContent = has(P.TLV.KEYMAP_REV) ? String(fields[P.TLV.KEYMAP_REV]) + '（设备报告）' : '未回传';
  var loaded = fields[P.TLV.SCORE_LOADED];
  $('stScore').textContent = has(P.TLV.SCORE_LOADED)
    ? (loaded === 0 ? '未装载' : (loaded === 1 ? '已装载' : '未知（' + loaded + '）'))
    : '未回传';
  if (tlv.max_score_bytes === 0) $('stScore').textContent += '（曲谱容量为0）';
  var rec = fields[P.TLV.REC_STATE];
  var currentRecStatus=rec!==undefined && rec>=0 && rec<=3 &&
    (!recCapture || (f.requestType===P.T.STATUS_REQ &&
      (state.recRequestSeq===null || ((f.seq-state.recRequestSeq)&65535)<32768)));
  if(currentRecStatus){state.recState=rec;state.recordingRequested=rec===P.RecState.RECORDING||rec===P.RecState.OVERFLOW;
    if(recordingActive())stopChallengeCollection('录音期间暂停成绩同步');else settleRecording();}
  if(currentRecStatus || !recCapture)$('stRec').textContent = has(P.TLV.REC_STATE)
    ? (rec === P.RecState.IDLE ? '空闲（设备报告）' : (P.REC_STATE_NAME[rec] || '未知（' + rec + '）'))
    : '未回传';
  $('deviceStatusNote').textContent = tlv.truncated
    ? '状态回传不完整；仅显示已成功解析的字段，请重新读取状态。'
    : state.fpgaOnline===false?'ESP已回应，FPGA尚未连通。请确认25K已下载当前程序及UART接线；通信恢复后页面会自动同步。'
    : '已收到FPGA状态。键位版本0、未装载和空闲均为设备回传值，不代表远程键位、曲谱或录音功能已接入。未回传表示设备没有提供该字段。';
  if(has(P.TLV.LINK_UP))$('connectionMsg').textContent=state.fpgaOnline?'手机与FPGA状态已同步；网络往返时间不代表琴键演奏延迟。':'手机已连接ESP，正在等待FPGA通信恢复。';

  state.capSeen = true;
  var previousDelayLimit = state.cap.max_delay_samples;
  state.cap = {
    max_score_bytes: (tlv.max_score_bytes === null ? null : tlv.max_score_bytes),
    max_score_events: (tlv.max_score_events === null ? null : tlv.max_score_events),
    max_delay_samples: (tlv.max_delay_samples === null ? null : tlv.max_delay_samples),
    supported_timbres: (tlv.supported_timbres === null ? null : tlv.supported_timbres)
  };
  state.capKnown = state.cap.max_score_bytes !== null &&
                   state.cap.max_score_events !== null;
  renderCapacity();
  renderAvailability();
  if (previousDelayLimit !== state.cap.max_delay_samples) renderParams();
  $('statusUpdated').textContent = '最近更新 ' + new Date().toLocaleTimeString();
});

link.on(P.T.KEYMAP_RSP, function (f) {
  var job = state.keymapJob;
  if (!job || job.phase !== 'read' || job.seq !== f.seq) return;
  try {
    var km = P.parseKeymap(f.payload);
    if (km.notes.some(function(n){return n>127;})) throw new Error('设备音高超出0～127');
    var matches = !job.expected || (job.revision===km.revision &&
      job.expected.every(function(n,i){return n===km.notes[i];}));
    state.keymap = km.notes;
    renderKeymap();
    $('stKeymapRev').textContent = String(km.revision);
    $('keymapRev').value = km.revision;
    $('keymapMsg').textContent = job.expected ? (matches ? '写入成功，已回读核对全部8键（版本 '+km.revision+'）'
      : '设备已确认写入，但回读与提交不一致；当前显示设备实际表，请重新核对。')
      : '已从设备读取（版本 ' + km.revision + '）';
    log('KEYMAP_RSP ' + km.notes.join(',') + ' rev=' + km.revision);
  } catch (e) { $('keymapMsg').textContent = '回读未确认：' + e.message; var readError=e; }
  state.keymapJob=null;renderAvailability();
  if(job.onRead)job.onRead(readError,km);
});

function renderEngineStatus(record) {
  var ids=['stVoices','stOscillators','stEngine'];
  if(!record){ids.forEach(function(id){$(id).textContent='未回传';});return;}
  if(!record.valid || record.length!==4){ids.forEach(function(id){$(id).textContent='设备数据异常';});return;}
  var value=record.value,mask=value&255,osc=(value>>>8)&65535,flags=value>>>24,voices=0;
  if(osc>256 || (flags&128)){ids.forEach(function(id){$(id).textContent='设备数据异常';});return;}
  for(var i=0;i<8;i++)if(mask&(1<<i))voices++;
  $('stVoices').textContent=String(voices);$('stOscillators').textContent=String(osc);
  var problems=[];
  if(flags&16)problems.push('音频链路异常或控制业务异常');
  if(flags&32)problems.push('通信接收溢出');
  if(flags&64)problems.push('曾发生削波，请降低音量');
  $('stEngine').textContent=problems.length ? problems.join('；') : (flags&1 ? '正常（读取时的快照）' : '压力传感器校准中');
}
function renderPanelStatus(value,fullU1) {
  var ids=['stPanelMode','stLocalScore','stPanelField','stMasterGain','stPanelTimbre','stEncoder'];
  if(value===undefined || !(value & 0x400000)) {
    ids.forEach(function(id){$(id).textContent='未接入';});return;
  }
  var gain=value&65535,field=(value>>>18)&3;
  var timbre=((value>>>16)&3)+(fullU1 ? ((value>>>24)&3)*4 : 0);
  if(gain>32768 || (!fullU1 && field!==0 && field!==3) || timbre>6) {
    ids.forEach(function(id){$(id).textContent='设备数据异常';});return;
  }
  state.panelMasterGain=gain;
  $('stPanelField').textContent=(value&0x200000) ? [featureReady(16)?'预设':'音色','显示模式','亮度','主音量'][field] : (fullU1 ? '弯音（演奏模式）' : '未启用');
  $('stMasterGain').textContent=(gain*100/32768).toFixed(1)+'%';
  $('stPanelTimbre').textContent=['正弦','锯齿','方波','三角','钢琴','管风琴','分量验证'][timbre];
  $('stEncoder').textContent=(value&0x100000) ? '检测到无效跳变，请检查接触' : '正常';
}

function readDeviceKeymap(expected,revision,onRead) {
  state.keymapJob={phase:'read',seq:link.seq&65535,expected:expected,revision:revision,onRead:onRead};
  $('keymapMsg').textContent=expected ? '设备已应用，正在回读核对…' : '正在读取设备键位…';
  renderAvailability();
  var sent=link.sendReliable(P.T.KEYMAP_GET,new Uint8Array(0),'读取键位',function(status,name){
    if(status!==P.AckStatus.OK) finishKeymapFailure('回读未确认：'+name);
  });
  if(!sent) finishKeymapFailure('回读未确认：未连接');
}
function finishKeymapFailure(message) {
  var job=state.keymapJob;
  state.keymapJob=null;$('keymapMsg').textContent=message;renderAvailability();
  if(job&&job.onRead)job.onRead(new Error(message));
}

link.on(P.T.PARAM_RSP, function (f) {
  var r = P.parseParamRsp(f.payload);
  state.params[r.id] = { value: r.value, state: r.state, readback:r.state===P.AckStatus.OK };
  if(r.id===42){state.params[42].readAt=nowMs();state.holdFeedback=r.state===P.AckStatus.OK?null:'保持状态未读回：'+(P.ACK_STATUS_NAME[r.state]||r.state);}
  if(r.id===6&&r.state===P.AckStatus.OK)state.panelMasterGain=r.value;
  var job=state.paramJob;
  if(job && job.phase==='read' && job.id===r.id && job.seq===f.seq){
    state.paramJob=null;
    if(r.state===P.AckStatus.OK && r.value===job.value && paramDrafts[r.id]===job.draft)delete paramDrafts[r.id];
    $('paramMsg').textContent=r.state!==P.AckStatus.OK ? '回读未确认：'+(P.ACK_STATUS_NAME[r.state] || r.state) :
      (r.value===job.value ? '写入成功，已回读核对 '+P.paramLabel(r.id)+'='+r.value :
        '设备当前值为 '+r.value+'，与写入值 '+job.value+' 不同，请核实本地调节或重新读取。');
    if(job.id===6)state.homeGainFeedback=r.value===job.value&&r.state===P.AckStatus.OK?null:$('paramMsg').textContent;
    if(job.id===42)state.holdFeedback=r.value===job.value&&r.state===P.AckStatus.OK?null:$('paramMsg').textContent;
    renderAvailability();
  }
  handlePresetReadback(f,r);
  if(!state.paramJob && [5,32,33,34,35,36,37,38].indexOf(r.id)>=0 && r.state===P.AckStatus.OK)state.preset.readAt=0;
  renderParams();
  log('PARAM_RSP ' + P.paramLabel(r.id) + ' = ' + r.value +
      ' [' + (P.ACK_STATUS_NAME[r.state] || r.state) + ']');
  renderHomeState();
});

link.on(P.T.PARAM_RESULT, function (f) {
  var r = P.parseParamResult(f.payload);
  state.params[r.id] = state.params[r.id] || {};
  state.params[r.id].state = r.state;
  renderParams();
  var name = P.paramLabel(r.id);
  var st = P.ACK_STATUS_NAME[r.state] || r.state;
  if(!state.paramJob)$('paramMsg').textContent = name + ' → ' + st +
    (r.state === P.AckStatus.PENDING ? '（FPGA 侧尚未接线，未生效）' : '');
  log('PARAM_RESULT ' + name + ' → ' + st + ' detail=' + r.detail);
});

link.on(P.T.SCORE_STATUS, function (f) {
  var st = f.payload.length ? f.payload[0] : 0;
  // A status packet may arrive after the ACK. Keep the operation result intact.
  $('stScore').textContent = ['未装载','上传中','已就绪','指引中','上传失败'][st] || ('状态码 '+st);
  log('SCORE_STATUS ' + hexOf(f.payload));
});

link.on(P.T.REC_STATUS, function (f) {
  if(f.payload.length!==16 || f.payload[0]>3){log('忽略无效REC_STATUS，保留当前录音状态');return;}
  var st = f.payload.length ? f.payload[0] : 0;
  state.recState = st;
  state.recordingRequested=st===P.RecState.RECORDING || st===P.RecState.OVERFLOW;
  if(recordingActive())stopChallengeCollection('录音期间暂停成绩同步');
  $('recState').textContent = (P.REC_STATE_NAME[st] || ('0x' + st.toString(16))) +
    '（原始 ' + hexOf(f.payload) + '）';
  $('stRec').textContent = P.REC_STATE_NAME[st] || ('0x' + st.toString(16));
  if (st === P.RecState.OVERFLOW) log('★ 设备报告录音缓冲溢出，后续样本会有缺口');
  if(st!==P.RecState.RECORDING && st!==P.RecState.OVERFLOW)settleRecording();
  log('REC_STATUS ' + hexOf(f.payload));
});

link.on(P.T.AUDIO_DATA, function (f) {
  if(state.recSaved)return;
  try {
    state.rec.push(f);
    scheduleRecStats();
    if(recCapture&&recCapture.phase==='stopping')settleRecording();
  } catch (e) { log('★ AUDIO_DATA 解析失败：' + e.message); }
});

link.on(P.T.AUDIO_GAP, function (f) {
  if(state.recSaved)return;
  var g = P.parseAudioGap(f.payload);
  state.rec.noteGap(g);
  if(recCapture&&recCapture.phase==='stopping')settleRecording();
  scheduleRecStats();
  log('★ AUDIO_GAP 丢失 ' + g.count + ' 个采样（起始 ' + g.first_missing + '）');
});

link.on(P.T.WAV_INFO, function (f) {
  log('WAV_INFO ' + hexOf(f.payload));
  $('lbInfo').textContent = 'WAV_INFO：' + hexOf(f.payload);
});

link.on(P.T.STATS_RSP, function (f) {
  var s = P.parseStatsRsp(f.payload);
  $('stDevCrc').textContent = String(s.crc_errors);
  $('lbInfo').textContent = '设备统计（FPGA 侧计数器）：\n' + JSON.stringify(s, null, 2);
  log('STATS_RSP ' + JSON.stringify(s));
});

link.on(P.T.LOG, function (f) {
  var s = '';
  for (var i = 0; i < f.payload.length; i++) s += String.fromCharCode(f.payload[i]);
  log('设备日志：' + s);
});

link.on(P.T.ERROR, function (f) { log('★ 设备 ERROR ' + hexOf(f.payload)); });
link.on(P.T.NACK, function (f) { log('★ 设备 NACK ' + hexOf(f.payload)); });

link.on(P.T.LOOPBACK_DATA, function (f) {
  var seq32 = (f.payload[0] | (f.payload[1] << 8) | (f.payload[2] << 16) | (f.payload[3] * 16777216)) >>> 0;
  var payloadBytes = f.payload.length - 8;
  var kind = state.lb.seqs.check(seq32 & 0xFFFF);
  if (kind === 'gap') state.lb.lost += state.lb.seqs.dropped - (state.lb.lost || 0);
  state.lb.frames++;
  state.lb.bytes += payloadBytes;
  if (state.lb.t0 === null) state.lb.t0 = nowMs();
  state.lb.t1 = nowMs();
  updateLoopback();
});

// ------------------------------------------------------------------ render

function renderKeymap() {
  var grid = $('keymapGrid');
  grid.innerHTML = '';
  for (var i = 0; i < 8; i++) {
    var wrap = document.createElement('div');
    wrap.className = 'key';
    var label = document.createElement('label');
    label.textContent = '键 ' + (i + 1) + '（J3-' + (23 + i) + '）';
    var input = document.createElement('input');
    input.type = 'number';
    input.min = 0;
    input.max = 127;
    input.value = state.keymap[i];
    input.disabled = !!state.keymapJob;
    input.id = 'key-note-' + i;
    input.setAttribute('aria-label', '琴键' + (i+1) + '的MIDI音高');
    label.setAttribute('for', input.id);
    input.dataset.index = i;
    var name = document.createElement('span');
    name.className = 'muted';
    name.textContent = P.noteName(state.keymap[i]);
    input.addEventListener('input', (function (idx, nm, inp) {
      return function () {
        state.keymap[idx] = inp.value.trim() === '' ? NaN : Number(inp.value);
        nm.textContent = Number.isInteger(state.keymap[idx]) && state.keymap[idx]>=0 && state.keymap[idx]<=127
          ? P.noteName(state.keymap[idx]) : '请输入0～127整数';
      };
    })(i, name, input));
    wrap.appendChild(label);
    wrap.appendChild(input);
    wrap.appendChild(name);
    grid.appendChild(wrap);
  }
}

/** U1 §4: show the capacity the device actually reported, or say it is unknown. */
function renderCapacity() {
  function num(v, suffix) {
    return (v === null || v === undefined) ? '未知' : (v + (suffix || ''));
  }
  if ($('capBytes')) {
    $('capBytes').textContent = num(state.cap.max_score_bytes, ' 字节');
    $('capEvents').textContent = num(state.cap.max_score_events, ' 个事件');
    $('capDelay').textContent = num(state.cap.max_delay_samples, ' 采样');
    $('capTimbres').textContent = (state.cap.supported_timbres === null)
      ? '未知' : ('位图 0x' + state.cap.supported_timbres.toString(16).padStart(4, '0'));
    $('capNote').textContent = state.capKnown
      ? '曲谱容量来自设备 STATUS（TLV 8/9），上传前按此约束。'
      : (state.capSeen
        ? '设备未报告曲谱容量（缺 TLV 8/9），本页不会假定旧的大容量上限。'
        : '尚未读取设备状态：容量未知，上传前请先“读取状态”。');
    $('capNote').className = state.capKnown ? 'note' : 'note badCol';
  }
}

/** Keep the protocol table reusable; apply this device's advertised limit locally. */
function deviceParamDefinition(id) {
  var definition = Object.assign({}, P.PARAM_INFO[id]);
  definition.rangeText = P.paramRangeText(id);
  if (id === P.PARAM_ID.delay_samples) {
    var maximum = state.cap.max_delay_samples;
    if (Number.isInteger(maximum) && maximum >= 0) {
      definition.max = Math.min(definition.max, maximum);
      definition.rangeText = definition.max < definition.min ? '当前设备不支持'
        : definition.min + '..' + definition.max + '（设备）';
    } else {
      definition.rangeText = '设备上限未回传（协议 ' + definition.rangeText + '）';
    }
  }
  return definition;
}

function writeDeviceParam(id,value) {
  if(state.factoryJob||state.practiceJob)return;
  preemptPresetPoll();
  if(state.paramJob || state.paramScan || state.preset.job)return;
  if(id===P.PARAM_ID.scene_id){applyPreset(value);return;}
  if(challengeLocked() && (id===1 || id===12)){$('paramMsg').textContent='本局已锁定速度与去抖，请先停止挑战。';return;}
  var definition = deviceParamDefinition(id);
  if (!Number.isInteger(value)) { $('paramMsg').textContent = '请输入整数参数值'; return; }
  if (definition.min !== null && (value < definition.min || value > definition.max)) {
    $('paramMsg').textContent = '★ ' + P.paramLabel(id) + ' 超出范围 ' +
      definition.rangeText + '，未发送';
    return;
  }
  var draft=paramDrafts[id];
  var job={id:id,value:value,phase:'write',draft:draft!==undefined&&draft.trim()!==''&&Number(draft)===value?draft:undefined};state.paramJob=job;
  function fail(message){if(state.paramJob!==job)return;state.paramJob=null;$('paramMsg').textContent=message;if(id===6)state.homeGainFeedback=message;if(id===42){state.holdFeedback=message;state.holdReadAt=0;}renderAvailability();renderParams();}
  $('paramMsg').textContent='正在写入 '+P.paramLabel(id)+'，等待设备应用…';renderAvailability();renderParams();
  if(!link.sendReliable(P.T.PARAM_SET,P.packParamSet(id,value),'写入参数',function(status,name){
    if(state.paramJob!==job)return;
    if(status!==P.AckStatus.OK){fail('写入未确认：'+name+'；可重新读取设备值。');return;}
    job.phase='read';job.seq=link.seq&65535;
    $('paramMsg').textContent='设备已应用，正在回读核对…';
    if(!link.sendReliable(P.T.PARAM_GET,P.packParamGet(id),'核对参数',function(result,resultName){
      if(result!==P.AckStatus.OK)fail('回读未确认：'+resultName);
    }))fail('回读未确认：未连接');
  }))fail('写入未确认：未连接');
}

function queryDeviceParams() {
  if(state.factoryJob||state.practiceJob)return;
  preemptPresetPoll();
  if(state.paramScan || state.paramJob || state.preset.job || !link.connected())return;
  var ids=Object.keys(P.PARAM_INFO).map(Number).filter(function(id){return P.PARAM_INFO[id].kind!==P.ParamKind.STRING;}).sort(function(a,b){return a-b;});
  var scan={index:0};state.paramScan=scan;renderAvailability();
  function next(){
    if(state.paramScan!==scan)return;
    if(scan.index===ids.length){state.paramScan=null;$('paramMsg').textContent='查询完成：已读取 '+ids.length+' 项响应，可写项以成功回读结果为准。';renderAvailability();renderParams();return;}
    var id=ids[scan.index++];$('paramMsg').textContent='正在查询 '+scan.index+' / '+ids.length+'：'+P.paramLabel(id);
    if(!link.sendReliable(P.T.PARAM_GET,P.packParamGet(id),'查询参数',function(status,name){
      if(status===null){state.paramScan=null;$('paramMsg').textContent='查询中断：'+name;renderAvailability();return;}
      setTimeout(next,0);
    })){state.paramScan=null;renderAvailability();}
  }
  next();
}

// Keep editor nodes and unsent drafts independent of device telemetry.
var paramRows={},paramDrafts={};
function renderParams() {
  var body=$('paramTable').getElementsByTagName('tbody')[0];
  var friendly={1:'按键去抖时间',2:'键位版本',3:'压力最低增益',4:'压力死区',5:'音色',6:'整机音量',
    7:'蓝牙名称',8:'Wi-Fi网络',9:'录音采样率',10:'录音位深',11:'录音声道',12:'曲谱速度',13:'显示屏亮度',
    16:'弯音',17:'颤音深度',18:'颤音速率',32:'效果模式',33:'效果混合',34:'反馈强度',35:'延迟长度',
    36:'合唱深度',37:'合唱速率',38:'混响预设',39:'演奏预设',40:'配置版本',41:'预设状态',42:'按键保持'};
  Object.keys(P.PARAM_INFO).map(Number).sort(function(a,b){return a-b;}).forEach(function(id){
    var info=deviceParamDefinition(id),st=state.params[id]||{},name=P.paramLabel(id),writable=P.paramWritable(id);
    var available=!info.pending||(st.readback&&st.state===P.AckStatus.OK),row=paramRows[id];
    var visible=($('paramFilter').value||'available')!=='available'||(available&&info.kind!==P.ParamKind.STRING);
    // An edited field stays visible even when a preset invalidates its old readback.
    visible=visible||paramDrafts[id]!==undefined;
    if(!visible){if(row&&Array.prototype.indexOf.call(body.children,row.tr)>=0)body.removeChild(row.tr);return;}
    if(!row){
      var tr=document.createElement('tr'),cells=[];
      ['参数','ID','归属','范围','默认','待写入值','设备当前值 / 结果','操作'].forEach(function(label){
        var td=document.createElement('td');td.setAttribute('data-label',label);cells.push(td);tr.appendChild(td);
      });
      cells[0].textContent=friendly[id]||name;cells[0].title=info.note||name;
      var code=document.createElement('small');code.textContent=name;cells[0].appendChild(code);
      cells[1].textContent='0x'+id.toString(16).padStart(2,'0');cells[2].textContent=info.owner;
      cells[4].textContent=info.def===null||info.def===undefined?'—':String(info.def);
      row=paramRows[id]={tr:tr,cells:cells};
      if(writable){
        var input=document.createElement('input');input.type='number';input.dataset.paramId=id;
        input.setAttribute('aria-label',name+'参数值');cells[5].appendChild(input);row.input=input;
        var hint=document.createElement('small');cells[5].appendChild(hint);row.hint=hint;
        input.addEventListener('input',function(){paramDrafts[id]=input.value;hint.textContent='未写入';var current=state.params[id]||{};row.reset.disabled=current.value===undefined||current.state!==P.AckStatus.OK;});
        var write=document.createElement('button');write.textContent='写入';row.write=write;
        write.addEventListener('click',function(){writeDeviceParam(id,input.value.trim()===''?NaN:Number(input.value));});cells[7].appendChild(write);
      }
      var read=document.createElement('button');read.textContent='读取';row.read=read;
      read.addEventListener('click',function(){preemptPresetPoll();link.sendReliable(P.T.PARAM_GET,P.packParamGet(id),'PARAM_GET '+name);});cells[7].appendChild(read);
      if(writable){
        var reset=document.createElement('button');reset.textContent='使用设备值';row.reset=reset;
        reset.addEventListener('click',function(){delete paramDrafts[id];renderParams();});cells[7].appendChild(reset);
      }
    }
    if(Array.prototype.indexOf.call(body.children,row.tr)<0)body.appendChild(row.tr);
    var busy=!!(state.factoryJob||state.practiceJob||state.paramJob||state.paramScan||presetControlBusy());
    row.tr.className=available?'':'rowPending';row.cells[3].textContent=info.rangeText;
    row.read.disabled=info.kind===P.ParamKind.STRING||!link.connected()||busy;
    row.cells[6].textContent=(st.value!==undefined?String(st.value)+' · ':'')+(st.state!==undefined?(P.ACK_STATUS_NAME[st.state]||st.state):available?'未查询':'尚未回读');
    row.cells[6].className=st.state===P.AckStatus.OK?'okCol':!available?'pendingCol':'';
    if(row.input){
      var draft=paramDrafts[id],value=draft!==undefined?draft:st.value!==undefined?String(st.value):info.def==null?'':String(info.def);
      if(row.input.value!==value)row.input.value=value;
      row.input.disabled=challengeLocked()&&(id===1||id===12);
      if(info.min!==null)row.input.min=info.min;if(info.max!==null)row.input.max=info.max;
      row.hint.textContent=draft!==undefined?'未写入 · 回读不会覆盖':'与设备回读同步';
      row.write.disabled=!available||!link.connected()||busy||(info.min!==null&&info.max<info.min)||row.input.disabled;
      row.write.title=!available?'先读取设备，成功回读后可写入':'写入后回读核对 '+name;
      row.reset.disabled=draft===undefined||st.value===undefined||st.state!==P.AckStatus.OK;
    }else row.cells[5].textContent='—';
  });
}

var recStatsTimer=null;
function scheduleRecStats(){if(recStatsTimer!==null)return;recStatsTimer=setTimeout(function(){recStatsTimer=null;updateRecStats();},100);}
function updateRecStats() {
  clearTimeout(recStatsTimer);recStatsTimer=null;
  var s = state.rec.summary();
  $('recSamples').textContent = String(s.samples);
  $('recDur').textContent = s.duration_s.toFixed(3) + ' s';
  $('recFrames').textContent = String(s.frames);
  $('recGaps').textContent = String(s.gap_events);
  $('recSilence').textContent = String(s.inserted_silence_samples);
  $('recOops').textContent = String(s.out_of_order_frames) +
    (s.duplicated_frames ? '（重复帧 ' + s.duplicated_frames + '，已按唯一序号计数）' : '');
  if ($('recDup')) {
    $('recDup').textContent = s.duplicated_frames + ' 帧 / ' + s.replayed_samples + ' 采样';
  }
  $('recComplete').textContent = (s.frames === 0) ? '无数据'
    : (s.complete ? '连续（无缺口）' : '不完整（' + s.gap_events + ' 处缺口）');
  $('recComplete').className = (s.frames === 0) ? '' : (s.complete ? 'okCol' : 'badCol');
  drawWave();
}

function drawWave() {
  var c = $('wave');
  var g = c.getContext('2d');
  g.clearRect(0, 0, c.width, c.height);
  g.strokeStyle = '#888';
  g.beginPath();
  g.moveTo(0, c.height / 2);
  g.lineTo(c.width, c.height / 2);
  g.stroke();
  var chunks = state.rec.chunks;
  if (!chunks.length) return;
  // Scope follows the latest 2048 samples, rather than redrawing the beginning
  // of a long recording. Cost is independent of recording duration.
  var count=Math.min(2048,state.rec.pcmLength()),recent=new Int16Array(count),offset=count;
  for(var n=chunks.length-1;n>=0 && offset>0;n--){
    var take=Math.min(offset,chunks[n].length);offset-=take;
    recent.set(chunks[n].subarray(chunks[n].length-take),offset);
  }
  if(!count)return;
  g.strokeStyle = '#171717';
  g.beginPath();
  var x = 0, first = true;
  for (x=0;x<c.width;x++) {
      var sample=recent[Math.min(count-1,Math.floor(x*count/c.width))];
      var y = c.height / 2 - (sample / 32768) * (c.height / 2 - 2);
      if (first) { g.moveTo(x, y); first = false; } else { g.lineTo(x, y); }
  }
  g.stroke();
}

function updateLoopback() {
  var lb = state.lb;
  $('lbFrames').textContent = String(lb.frames);
  $('lbLost').textContent = String(lb.seqs.dropped);
  $('lbCrc').textContent = String(link.parser.stats.crc_error);
  if (lb.t0 !== null && lb.t1 !== null && lb.t1 > lb.t0) {
    var secs = (lb.t1 - lb.t0) / 1000;
    var rate = lb.bytes / 1024 / secs;
    $('lbRate').textContent = rate.toFixed(1) + ' kB/s（' + secs.toFixed(2) + ' s 窗口）';
    $('lbWindow').textContent = secs.toFixed(2) + ' s';
  }
}

// ------------------------------------------------------------------ actions

function showAppTab(name){
  var buttons=$('tabs').getElementsByTagName('button');for(var i=0;i<buttons.length;i++)if(buttons[i].dataset.tab===name){buttons[i].click();return;}
}
function closeConnectionGuide(){var dialog=$('connectionGuide');if(dialog.close)dialog.close();else dialog.removeAttribute('open');state.connectionOpening=false;}
function openConnectionGuide(){
  var dialog=$('connectionGuide');renderHomeState();if(!dialog.open){if(dialog.showModal)dialog.showModal();else dialog.setAttribute('open','');}
}
function readKeyHold(){
  if(!featureReady(64)||state.paramJob||state.paramScan||state.practiceJob||state.factoryJob)return;
  state.holdReadAt=nowMs();
  link.sendReliable(P.T.PARAM_GET,P.packParamGet(42),'读取按键保持',function(status,name){
    if(status!==P.AckStatus.OK){state.holdFeedback='读取未确认：'+name;renderKeyHold();}
  });
}
function renderKeyHold(){
  if(!$('btnKeyHold'))return;
  var ready=featureReady(64),record=state.params[42],job=state.paramJob;
  var known=ready&&record&&record.readback&&record.state===P.AckStatus.OK&&
    (record.value===0||record.value===1);
  var stale=known&&nowMs()-record.readAt>=5000;
  var on=known&&record.value===1,busy=!!(state.factoryJob||state.practiceJob||job||state.paramScan||presetControlBusy());
  $('keyHoldBadge').textContent=known?((on?'已开启':'已关闭')+(stale?'（上次回读）':'')):'未同步';
  $('btnKeyHold').textContent=on?'关闭并释放':'开启保持';
  $('btnKeyHold').setAttribute('aria-pressed',on?'true':'false');
  $('btnKeyHold').disabled=!known||busy||(!on&&state.challenge.locked);
  $('btnKeyHoldRefresh').disabled=!ready||busy;
  $('keyHoldState').textContent=job&&job.id===42?'正在应用并回读核对…':
    !link.connected()?'连接后读取设备保持状态。':
    state.fpgaOnline===false?'FPGA 尚未连通，等待恢复。':
    state.fpgaCaps===null?'正在同步设备能力…':!ready?'当前固件不支持按键保持。':
    state.holdFeedback||(state.challenge.locked?(on?'挑战会自动关闭保持，等待设备回读。':'挑战中使用正常按键，保持已关闭。'):
      !known?'正在读取设备保持状态…':on?'逐个点按即可组成和弦，压力片仍控制音量。':'按下发声，松开释放。');
}
function renderHomeState(){
  renderKeyHold();
  if(!$('homeGain'))return;
  var connected=link.connected(),ready=connected&&state.fpgaOnline===true&&state.fpgaCaps!==null;
  var stage=state.connecting?'正在连接':!connected?'尚未连接':ready?'乐器已就绪，可演奏':state.fpgaOnline===false?'手机已连接，FPGA尚未连通':'手机已连接，正在同步FPGA';
  $('connectionStage').textContent=stage;
  if(!state.connecting)$('linkText').textContent=!connected?(state.connectionSummary||'未连接'):ready?(state.source==='simulated'?'模拟连接':'已就绪'):state.fpgaOnline===false?'FPGA离线':'同步中';
  $('btnConnectionDisconnect').disabled=!connected&&!state.connecting;
  $('btnConnectionResync').disabled=!connected||!!state.practiceJob||!!state.factoryJob||recordingActive();
  $('btnWifiConnect').disabled=!!state.connecting||!!state.factoryJob||!!state.practiceJob||recordingActive()||!!recCapture;
  $('btnApConnect').disabled=$('btnWifiConnect').disabled;
  $('btnOpenWifiSettings').disabled=$('btnWifiConnect').disabled;
  $('btnOpenWifiSettings').className=nativeAvailable()&&typeof TangNative.openWifiSettings==='function'?'':'hidden';
  $('btnBleConnect').disabled=$('btnWifiConnect').disabled;
  $('btnOpenLanSetup').className=nativeAvailable()?'':'hidden';
  $('connectionBleChoice').className=nativeAvailable()?'connection-choice':'connection-choice hidden';
  var gain=state.panelMasterGain,job=state.paramJob;
  var known=Number.isInteger(gain)&&gain>=0&&gain<=32768;
  if(!state.homeGainEditing){var target=job&&job.id===6?job.value:gain;if(Number.isInteger(target))$('homeGain').value=Math.round(target*100/32768);}
  $('homeGain').disabled=!ready||!known||!!state.factoryJob||!!state.practiceJob||!!(state.paramJob||state.paramScan||presetControlBusy());
  $('homeGainValue').textContent=state.homeGainEditing?$('homeGain').value+'%':known?Math.round(gain*100/32768)+'%':'未同步';
  $('homeGainState').textContent=job&&job.id===6?'正在应用并核对音量…':state.homeGainFeedback|| (known?'松开滑块后应用到乐器。':'连接后读取设备音量。');
  $('btnHomeRecord').textContent=recordingActive()?'查看录音':'去录音';
  if(ready&&state.connectionOpening)closeConnectionGuide();
}
function connectVia(url){
  if(state.connecting||state.factoryJob||state.practiceJob||recordingActive()||recCapture)return Promise.resolve();
  if(link.connected()){link.close();setLink(false,'切换连接');}
  state.connectionOpening=true;return doConnect(url);
}
function initConnectionGuide(){
  $('btnConnect').addEventListener('click',openConnectionGuide);
  $('btnConnectionClose').addEventListener('click',closeConnectionGuide);
  $('btnApConnect').addEventListener('click',function(){connectVia('ws://192.168.4.1/ws');});
  $('btnOpenWifiSettings').addEventListener('click',function(){
    if(!nativeAvailable()||typeof TangNative.openWifiSettings!=='function')return;
    $('connectionMsg').textContent='请在手机Wi-Fi设置中连接FPGA-Instrument，返回后点“ESP热点直连”。';
    TangNative.openWifiSettings();
  });
  $('btnWifiConnect').addEventListener('click',function(){
    var url=$('wsUrl').value.trim();
    if(/^ws:\/\/192\.168\.4\.1(?::80)?\/ws\/?$/.test(url)){
      $('connectionMsg').textContent='局域网地址尚未配置。可直接选择“ESP热点直连”，或点“设置乐器Wi-Fi”配置联网。';
      return;
    }
    connectVia(url);
  });
  $('btnConnectionResync').addEventListener('click',resyncDevice);
  $('btnConnectionDisconnect').addEventListener('click',function(){
    state.connectionAttempt=(state.connectionAttempt||0)+1;link.close();setLink(false,'已断开');state.connectionOpening=false;$('connectionMsg').textContent='已断开，板上演奏继续运行。';renderHomeState();
  });
  $('btnOpenLanSetup').addEventListener('click',function(){closeConnectionGuide();showAppTab('settings');$('deviceConnectionSettings').open=true;if($('lanSetup').scrollIntoView)$('lanSetup').scrollIntoView({block:'start'});});
  $('homeGain').addEventListener('input',function(){state.homeGainEditing=true;$('homeGainValue').textContent=this.value+'%';});
  $('homeGain').addEventListener('change',function(){state.homeGainEditing=false;state.homeGainFeedback=null;writeDeviceParam(6,Math.round(Number(this.value)*32768/100));renderHomeState();});
  $('btnKeyHold').addEventListener('click',function(){
    if(this.disabled)return;
    state.holdFeedback=null;writeDeviceParam(42,state.params[42].value===1?0:1);
  });
  $('btnKeyHoldRefresh').addEventListener('click',readKeyHold);
  $('btnHomeRecord').addEventListener('click',function(){showAppTab('record');});
}
function doConnect(transportUrl) {
  if (state.connecting) return Promise.resolve();
  var url = typeof transportUrl==='string' ? transportUrl : $('wsUrl').value.trim();
  if (link.connected()) {
    link.close();
    setLink(false, '已断开');
    log('已主动断开');
    $('connectionMsg').textContent = '已断开手机页面；本地琴键演奏继续由FPGA运行。';
    return Promise.resolve();
  }
  try {
    var address = new URL(url);
    if (!(url==='ble://instrument' && nativeAvailable()) && address.protocol !== 'ws:' && address.protocol !== 'wss:') throw new Error('invalid protocol');
  } catch (error) {
    $('connectionMsg').textContent = '地址无效，请填写设备连接地址，例如 ws://192.168.4.1/ws';
    $('wsUrl').focus(); return Promise.resolve();
  }
  state.connecting = true;
  var attempt=state.connectionAttempt=(state.connectionAttempt||0)+1;
  $('btnConnect').disabled = true;
  $('btnConnect').textContent = '连接中…';
  $('connectionMsg').textContent = url==='ble://instrument'?'正在连接蓝牙乐器，请保持手机蓝牙开启。':'正在连接设备。请确认手机与乐器在同一局域网，或连接ESP热点。';renderHomeState();
  log('正在连接 ' + url + ' …');
  return link.connect(url).then(function () {
    if(attempt!==state.connectionAttempt)return;
    setLink(true, url==='ble://instrument' ? '蓝牙已连接' : '已连接');
    if(url==='ble://instrument')setSource('esp32-c3','ESP32-C3 · BLE');
    $('connectionMsg').textContent = '手机已连接ESP，正在查询FPGA状态。网络往返时间不代表琴键演奏延迟。';
    log('已连接 ' + url);
    sendDeviceHello();
    requestDeviceStatus();
  }).catch(function (e) {
    if(attempt!==state.connectionAttempt)return;
    setLink(false, '失败');
    log('★ ' + e.message);
    $('connectionMsg').textContent = url==='ble://instrument' ? e.message : url==='ws://192.168.4.1/ws' ? '未连上ESP热点。请在手机Wi-Fi中连接FPGA-Instrument（密码instrument1234），再点“ESP热点直连”。' : '局域网连接失败。请检查设备地址、手机与乐器是否同网，再重试。';renderHomeState();
  });
}

function sendDeviceHello(){
  if(!link.connected() || (state.helloSeq!==null && link.pending[state.helloSeq]))return;
  var seq=link.seq&65535;state.helloSeq=seq;state.helloRequestedAt=nowMs();
  link.sendReliable(P.T.HELLO,new Uint8Array([0x03,P.VER,0x01,0x00,0x00,0x00]),'HELLO',function(status,name){
    if(status!==P.AckStatus.OK && state.helloSeq===seq){
      state.helloSeq=null;
      if(link.connected() && state.fpgaCaps===null)$('connectionMsg').textContent='设备握手未完成：'+resultLabel(status,name)+'；可重新握手。';
    }
  });
}

function resyncDevice(){
  if(!link.connected())return;
  if(recordingActive()||recCapture){$('connectionMsg').textContent='请先停止录音并等待保存完成，再重新同步设备。';return;}
  if(state.uploading || state.scoreControlBusy){$('connectionMsg').textContent='请先完成或取消当前曲谱操作，再重新同步设备。';return;}
  // A missing query response must not retain a preset/parameter lock across
  // an explicit recovery. Any SET already on the wire is checked by readback.
  link._cancelPending();
  resetDeviceStatus();renderAvailability();renderParams();
  $('connectionMsg').textContent='正在重新获取设备能力与实际状态…';
  sendDeviceHello();requestDeviceStatus();
}

function requestDeviceStatus() {
  if (!link.connected()) return;
  if(state.statusSeq!==null && link.pending[state.statusSeq])return;
  var seq=link.seq&65535;state.statusSeq=seq;state.statusRequestedAt=nowMs();
  $('deviceStatusNote').textContent = '正在读取FPGA状态…';
  link.sendReliable(P.T.STATUS_REQ, new Uint8Array(0), '读取状态', function(status,name) {
    if(state.statusSeq===seq)state.statusSeq=null;
    if (status !== P.AckStatus.OK) $('deviceStatusNote').textContent = '状态查询未完成：' + name + '。请重试并检查FPGA接线。';
  });
}

function resultLabel(status, name) {
  var labels = {0:'设备已确认',1:'请求序号已过期',2:'设备已处理过此请求',3:'参数格式有误',
    4:'设备不支持',5:'设备尚未确认，请稍后重试',6:'设备忙，请稍后重试',7:'设备内部错误'};
  if (name==='DISCONNECTED') return '连接已断开';
  if (name==='TIMEOUT') return '请求超时';
  return labels[status] || name || '未收到有效结果';
}

function deviceControl(bit,type,payload,label,target,onSuccess,onFailure) {
  if (!featureReady(bit)) { $(target).textContent='当前设备尚未提供这项功能，请查看本页的支持情况。';if(onFailure)onFailure(); return; }
  if(type===P.T.REC_CTRL && payload[0]===P.RecCmd.START)state.recordingRequested=true;
  if(type===P.T.REC_CTRL)state.recRequestSeq=link.seq&65535;
  $(target).textContent='已发送'+label+'，等待设备确认…';
  link.sendReliable(type,payload,label,function(status,name) {
    if(type===P.T.REC_CTRL && (status!==P.AckStatus.OK || payload[0]!==P.RecCmd.START))state.recordingRequested=false;
    $(target).textContent=label+'：'+resultLabel(status,name)+'。';
    if(status===P.AckStatus.OK && onSuccess) onSuccess();
    if(status!==P.AckStatus.OK && onFailure)onFailure();
  });
}

function controlScore(command,arg,label,onComplete) {
  var done=typeof onComplete==='function'?onComplete:null;
  function complete(error){if(done){var callback=done;done=null;callback(error);}}
  if(state.uploading || state.scoreControlBusy){if(done)done(new Error('设备正在处理曲谱操作'));return;}
  if(command===P.ScoreCmd.LOAD && challengeLocked()){$('scoreInfo').textContent='请先停止挑战再切换曲谱。';complete(new Error('请先停止挑战再切换曲谱'));return;}
  if(!featureReady(2)){$('scoreInfo').textContent='请连接支持曲谱的设备。';if(done)done(new Error('请连接支持曲谱的设备'));return;}
  state.scoreControlBusy=true;renderAvailability();
  $('scoreInfo').textContent=label+'：等待设备确认…';
  var sent=link.sendReliable(P.T.SCORE_CTRL,P.packScoreCtrl(command,arg),label,function(status,name){
    state.scoreControlBusy=false;renderAvailability();
    $('scoreInfo').textContent=label+'：'+resultLabel(status,name)+'。';
    if(command===P.ScoreCmd.PLAY && status===P.AckStatus.BAD_PAYLOAD){
      $('scoreInfo').textContent=(featureReady(32)?'设备未开始挑战，请查看上方预检原因。也请核对有效BPM须为20～300（曲谱BPM×倍率÷256）。':'设备未开始/继续指引。请检查当前曲谱与速度倍率：有效BPM须为20～300（曲谱BPM×倍率÷256）。')+
        '到参数页读取设备参数，调整0x0C速度倍率后重试；256为原速。';
    }
    if(status===P.AckStatus.OK){
      if(featureReady(32)){state.challenge.locked=command!==P.ScoreCmd.STOP && command!==P.ScoreCmd.LOAD;state.challenge.nextAt=0;renderAvailability();renderParams();}
      requestDeviceStatus();
    }
    complete(status===P.AckStatus.OK?null:new Error(resultLabel(status,name)));
  });
  if(!sent){state.scoreControlBusy=false;renderAvailability();$('scoreInfo').textContent='连接已断开，操作未确认。';complete(new Error('连接已断开，操作未确认'));}
}

function pingDevice() {
  if (!link.connected() || state.pingSent !== null) return;
  state.pingSent = nowMs(); state.pingSeq = link.seq;
  $('btnPing').disabled = true; $('btnPing').textContent = '测量中…';
  var body = new Uint8Array(4);
  new DataView(body.buffer).setUint32(0, Date.now() >>> 0, true);
  link.send(P.T.PING, body);
  state.pingTimer = setTimeout(function() {
    state.pingSent = null; $('stRtt').textContent = '超时，请重试';
    $('btnPing').textContent = '测试延迟'; renderAvailability();
  }, 2000);
}

function sendLoopbackOnce() {
  if (!link.connected() || state.source !== 'simulated') return;
  var n = Math.max(16, Math.min(512, parseInt($('lbLen').value, 10) || 508));
  var seq32 = link.seq * 1000 + (Date.now() & 0xFFFF);
  link.send(P.T.LOOPBACK_DATA, P.packLoopbackData(seq32, Date.now() & 0xFFFFFFFF, n - 8),
    'LOOPBACK_DATA');
}

/** Local pre-flight checks that mirror U1 §4 before anything is sent. */
function scoreLimits(forDevice) {
  var cap = forDevice && state.capKnown ? state.cap : null;
  var maxBytes = cap ? cap.max_score_bytes : P.BOARD_MAX_SCORE_BYTES;
  var maxEvents = cap ? cap.max_score_events : P.BOARD_MAX_SCORE_EVENTS;
  return {
    known: state.capKnown, seen: state.capSeen,
    maxBytes: maxBytes, maxEvents: maxEvents,
    // Unknown capacity: constrain with the board's known first-version limits
    // and say so, instead of silently assuming the old大 ceilings.
    basis: cap ? '设备回传' : '本地编辑上限'
  };
}

function buildScoreFromText(forDevice) {
  var limits = scoreLimits(forDevice);
  var lines = $('scoreText').value.split('\n');
  var timed = [], events = [], cursor = 0, count = 0;
  var tpb = Number($('scoreTpb').value);
  var tempo = Number($('scoreTempo').value);
  if (!Number.isInteger(tpb) || tpb < P.SCORE_PPQ_MIN || tpb > P.SCORE_PPQ_MAX) throw new Error('每拍刻度必须为24～960的整数');
  if (!Number.isInteger(tempo) || tempo < P.SCORE_BPM_MIN || tempo > P.SCORE_BPM_MAX) throw new Error('BPM必须为20～300的整数');
  for (var i = 0; i < lines.length; i++) {
    var t = lines[i].trim();
    if (!t || t.charAt(0) === '#') continue;
    var p = t.split(/\s+/).map(Number);
    if (p.length !== 4 || p.some(function(n) { return !Number.isFinite(n); })) {
      throw new Error('第 ' + (i + 1) + ' 行格式错误：' + lines[i]);
    }
    if (p[0] < 0 || p[3] <= 0 || !Number.isInteger(p[1]) || p[1] < 0 || p[1] > 127 ||
        !Number.isInteger(p[2]) || p[2] < 0 || p[2] > 127) throw new Error('第'+(i+1)+'行：起始拍需≥0、时长需>0，音高与力度须为0～127的整数');
    timed.push({at:Math.round(p[0]*tpb),index:i,note:p[1],velocity:p[2],durationTicks:Math.max(1,Math.round(p[3]*tpb))});
    count++;
  }
  timed.sort(function(a,b) { return a.at-b.at || a.index-b.index; });
  timed.forEach(function(event) {
    events.push({deltaTicks:event.at-cursor,note:event.note,velocity:event.velocity,durationTicks:event.durationTicks});
    cursor = event.at;
  });
  var name = $('scoreName').value.trim() || 'score';
  var tpb2 = tpb;
  // Names are measured in UTF-8 bytes (U1 §4), not UTF-16 code units.
  var nameBytes = P.utf8ByteLength(name);
  if (nameBytes > P.SCORE_NAME_MAX) {
    throw new Error('名称超出 47 字节 UTF-8（当前 ' + nameBytes + ' 字节），未发送');
  }
  if (!(tempo >= P.SCORE_BPM_MIN && tempo <= P.SCORE_BPM_MAX)) {
    throw new Error('BPM 必须在 20～300（当前 ' + tempo + '），未发送');
  }
  if (!(tpb2 >= P.SCORE_PPQ_MIN && tpb2 <= P.SCORE_PPQ_MAX)) {
    throw new Error('PPQ 必须在 24～960（当前 ' + tpb2 + '），未发送');
  }
  if (count > limits.maxEvents) {
    throw new Error('事件数 ' + count + ' 超出' + limits.basis +
      '容量 ' + limits.maxEvents + '，未发送');
  }
  // The App builds the container itself (FSC1, 14B header + name + 6B/event)
  // and carries CRC-32/IEEE into SCORE_BEGIN and SCORE_END (接口候选 §4.4).
  var bytes = P.buildScoreContainer({
    name: name, tempoBpm: tempo, ticksPerBeat: tpb2, notes: events,
    maxBytes: limits.maxBytes, maxEvents: limits.maxEvents
  });
  return {
    bytes: bytes,
    crc32: P.crc32Ieee(bytes),
    info: { name: name, name_bytes: nameBytes, tempo_bpm: tempo, notes: count,
            bytes: bytes.length, crc32: P.crc32Ieee(bytes),
            max_bytes: limits.maxBytes,
            max_events: limits.maxEvents, limits_from: limits.basis }
  };
}

var onlineScore=null,onlinePreview=null,onlineBusy=false,scoreBrowserOpen=false,sourceReading=false,sourcePage=0,sourceRenderer=null,sourceGeneration=0;
var ONLINE_EXAMPLE='https://www.mutopiaproject.org/ftp/MozartWA/KV265/guitar-duo-varV/guitar-duo-varV.mid';
function loadOnlineScore(bytes,source,license,documentModel){
  if(bytes.length>1048576)throw new Error('曲谱文件超过1 MiB');
  var magic=String.fromCharCode.apply(null,bytes.subarray(0,4));
  var model=documentModel?documentModel.model:magic==='FSC1'?P.parseScore(bytes):ScoreImport.parse(bytes);
  onlineScore={bytes:bytes,source:source,license:license||'许可未知',crc32:P.crc32Ieee(bytes).toString(16).padStart(8,'0'),model:model,midi:magic!=='FSC1',format:documentModel?documentModel.format:magic==='FSC1'?'fsc':'midi'};
  sourceGeneration++;sourcePage=0;sourceRenderer=null;$('sourceReader').className='source-reader hidden';$('sourceNotation').innerHTML='';$('onlineCompatibility').textContent='待检查';
  onlinePreview=null;$('btnOnlineApply').disabled=true;$('btnOnlineEvidence').disabled=true;
  var select=$('onlineTrack');select.innerHTML='';
  if(onlineScore.midi){
    model.tracks.forEach(function(track,i){var option=document.createElement('option');option.value=i;option.textContent=(i+1)+' · '+track.name+'（'+track.notes.length+'音）';select.appendChild(option);});
    select.value=Math.max(0,model.tracks.findIndex(function(track){return track.notes.length>0&&!(track.warnings&&track.warnings.length);}));
    $('onlineStart').value=0;$('onlineEnd').value=Math.min(8,model.endBeat);$('onlineTranspose').value=0;
  }else{var option=document.createElement('option');option.value=0;option.textContent='FSC1完整曲谱';select.appendChild(option);select.value=0;}
  ['onlineTrack','onlineStart','onlineEnd','onlineTranspose'].forEach(function(id){$(id).disabled=!onlineScore.midi;});
  $('onlineLicense').value=onlineScore.license;
  $('onlineInfo').textContent='已读取 '+bytes.length+' 字节；CRC32 '+onlineScore.crc32+'\n来源：'+source+'\n许可：'+onlineScore.license+'\n请选择片段并预览。';
}
function previewOnlineScore(){
  onlinePreview=null;$('btnOnlineApply').disabled=true;$('btnOnlineEvidence').disabled=true;
  try{
    if(!onlineScore)throw new Error('请先获取曲谱');
    if(recordingActive()||recCapture)throw new Error('请先完成录音，再解析和检查曲谱');
    var result;
    if(onlineScore.midi)result=ScoreImport.preview(onlineScore.model,{track:Number($('onlineTrack').value),start:Number($('onlineStart').value),end:Number($('onlineEnd').value),transpose:Number($('onlineTranspose').value),keymap:state.keymap,name:'在线练习片段'},P);
    else {
      var s=onlineScore.model;
      if(s.flags!==0||onlineScore.bytes[13]!==0)throw new Error('FSC1保留字段非零');
      if(s.notes.some(function(n){return !n[3];}))throw new Error('FSC1存在零时长音符');
      if(!s.notes.length)throw new Error('FSC1没有音符');
      P.buildScoreContainer({name:s.name,tempoBpm:s.tempo_bpm,ticksPerBeat:s.ticks_per_beat,notes:s.notes});
      result=Object.assign(ScoreImport.analyze(s.notes,state.keymap),{bytes:onlineScore.bytes,name:s.name,notes:s.notes,
        ppq:s.ticks_per_beat,tempo:s.tempo_bpm,sourceTempo:s.tempo_bpm,clipped:0,track:0});
    }
    var absent=Object.keys(result.unmapped).map(function(n){return P.noteName(Number(n))+'('+n+')×'+result.unmapped[n];});
    var limits=scoreLimits(true);
    if(result.notes.length>limits.maxEvents||result.bytes.length>limits.maxBytes)throw new Error('仅供阅读 / 需缩短片段：超过'+limits.basis+'（'+limits.maxEvents+'事件，'+limits.maxBytes+'字节）');
    onlinePreview=result;
    $('onlineCompatibility').textContent=result.playable?'可装载候选 · 上传时核对设备':'需适配 · 请选择声部、片段或移调';
    $('onlineInfo').textContent=result.notes.length+' 个音符，'+result.bytes.length+' 字节；最多同时 '+result.peak+' 音\n'+
      '输出 BPM '+result.tempo+'（来源 '+result.sourceTempo.toFixed(3)+'），PPQ '+result.ppq+(onlineScore.midi?'；起止时间量化至输出刻度':'；保留FSC1原始刻度')+'\n'+
      '边缘裁切 '+result.clipped+' 个音符；未覆盖音高：'+(absent.join('、')||'无')+'\n'+
      (result.playable?'可装载候选：按当前编辑中的八键配置通过检查。上传前会读取设备实际键位再核对。':'需适配 / 暂不可装载：'+scorePlayabilityError(result))+'\n来源：'+onlineScore.source+'\n许可：'+($('onlineLicense').value||'许可未知');
    $('btnOnlineApply').disabled=!result.playable;$('btnOnlineEvidence').disabled=false;
    return result;
  }catch(error){$('onlineCompatibility').textContent='仅供阅读 / 暂不可装载';$('onlineInfo').textContent='暂不可装载：'+error.message+'。原文件保持不变，可继续阅读或重新选择片段。';return null;}
}
function openScoreImport(){showAppTab('score');$('onlineWorkspace').open=true;if($('onlineWorkspace').scrollIntoView)$('onlineWorkspace').scrollIntoView({block:'start'});}
async function acceptScoreDocument(bytes,source,license,save){
  if(recordingActive()||recCapture)throw new Error('请先完成录音，再导入曲谱');
  var documentModel=await ScoreDocument.read(bytes,P,ScoreImport);
  if(recordingActive()||recCapture)throw new Error('录音已开始，请停止后重新导入');
  loadOnlineScore(bytes,source,license,documentModel);onlineScore.fetchedAt=new Date().toISOString();
  if(save)try{localStorage.setItem('tang-source-score-v1',JSON.stringify({bytes:bytesBase64(bytes),source:source,license:license||'许可未知',crc32:P.crc32Ieee(bytes)}));}catch(e){$('onlineInfo').textContent+='\n原谱未能缓存，可点击保存原文件。';}
  $('sourceReader').className='source-reader';previewOnlineScore();await showSourcePage();
}
async function showSourcePage(){
  if(!onlineScore||recordingActive()||recCapture||sourceReading)return;
  var score=onlineScore,token=sourceGeneration,host=$('sourceNotation'),model=score.model;
  sourceReading=true;renderAvailability();$('sourceReadState').textContent='正在显示原谱…';
  try{
    if(model.xml){
      if(!state.scoreLibrary)throw new Error('乐谱阅读器不可用');
      var engine=await state.scoreLibrary.rendererEngine();if(token!==sourceGeneration)return;
      if(recordingActive()||recCapture)throw new Error('请先完成录音');
      var first=sourcePage*8+1,last=Math.min(first+7,model.measures);
      if(!sourceRenderer){host.innerHTML='';sourceRenderer=new engine.OpenSheetMusicDisplay(host,{autoResize:false,backend:'svg',drawingParameters:'compact',drawTitle:false,drawSubtitle:false,drawComposer:false,drawPartNames:true,drawFromMeasureNumber:first,drawUpToMeasureNumber:last});await sourceRenderer.load(model.xml);}
      if(token!==sourceGeneration)return;
      if(recordingActive()||recCapture)throw new Error('请先完成录音');
      sourceRenderer.setOptions({drawFromMeasureNumber:first,drawUpToMeasureNumber:last});sourceRenderer.Zoom=0.65;sourceRenderer.render();
      $('sourceReadState').textContent='原版五线谱 · 第 '+first+'–'+last+' / '+model.measures+' 小节；每次显示 8 小节。练习转换另行检查。';
      $('btnSourceNext').disabled=last>=model.measures;
    }else{
      var ppq=score.midi?model.ppq:model.ticks_per_beat,notes=[],cursor=0;
      if(score.midi)model.tracks.forEach(function(t){if(!t.derived)t.notes.forEach(function(n){notes.push(n);});});
      else model.notes.forEach(function(n){cursor+=n[0];if(n[2])notes.push({at:cursor,end:cursor+n[3],note:n[1]});});
      var lo=sourcePage*16,hi=lo+16,total=notes.reduce(function(m,n){return Math.max(m,n.end/ppq);},0);
      var visible=notes.filter(function(n){return n.at/ppq<hi&&n.end/ppq>lo;}),pitches=Array.from(new Set(visible.map(function(n){return n.note;}))).sort(function(a,b){return b-a;});
      if(visible.length>1024)throw new Error('此段过密，请使用下一段或缩短源文件');
      var height=Math.max(100,pitches.length*22+30),svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 720 '+height+'" role="img" aria-label="原文件音符卷帘">';
      pitches.forEach(function(p,i){var y=25+i*22;svg+='<text x="0" y="'+(y+14)+'" font-size="12" fill="#333">'+P.noteName(p)+'</text><path d="M55 '+(y+21)+'H720" stroke="#ddd"/>';});
      for(var b=0;b<=16;b++)svg+='<text x="'+(55+b*40)+'" y="14" font-size="10" fill="#444">'+(lo+b)+'</text>';
      visible.forEach(function(n){var x=55+(Math.max(lo,n.at/ppq)-lo)*40,w=(Math.min(hi,n.end/ppq)-Math.max(lo,n.at/ppq))*40;svg+='<rect x="'+x+'" y="'+(28+pitches.indexOf(n.note)*22)+'" width="'+Math.max(1,w)+'" height="14" rx="2" fill="#242424"/>';});
      host.innerHTML=svg+'</svg>';$('sourceReadState').textContent='原文件音符卷帘 · 第 '+lo+'–'+hi+' 拍（全部轨道）；MIDI / FSC1 不含原版五线谱排版。';$('btnSourceNext').disabled=hi>=total;
    }
    $('btnSourcePrevious').disabled=sourcePage===0;
  }catch(error){if(token===sourceGeneration)$('sourceReadState').textContent='原谱显示未完成：'+error.message;}
  finally{sourceReading=false;renderAvailability();}
}
function onlineEvidence(){
  return {source:onlineScore.source,license:$('onlineLicense').value||'许可未知',source_crc32:onlineScore.originalEvidence ? onlineScore.originalEvidence.source_crc32 : onlineScore.crc32,
    parent_conversion:onlineScore.originalEvidence||null,
    fetched_or_imported_utc:onlineScore.fetchedAt||null,track:onlinePreview.track,start_beat:onlinePreview.start,end_beat:onlinePreview.end,
    transpose:onlinePreview.transpose||0,output_crc32:P.crc32Ieee(onlinePreview.bytes).toString(16).padStart(8,'0'),
    note_count:onlinePreview.notes.length,clipped:onlinePreview.clipped,peak:onlinePreview.peak,keymap_checked:onlinePreview.keymap.slice(),
    conflicts:onlinePreview.conflicts,guide_conflicts:onlinePreview.guideConflicts,device_mapping_verified:false,
    purpose:'note guidance only; no PCM or automatic performance'};
}
function applyOnlineScore(){
  var result=previewOnlineScore();if(!result||!result.playable)return;
  var s=P.parseScore(result.bytes),at=0;
  $('scoreName').value=s.name;$('scoreTempo').value=s.tempo_bpm;$('scoreTpb').value=s.ticks_per_beat;
  $('scoreText').value=s.notes.map(function(n){at+=n[0];return [at/s.ticks_per_beat,n[1],n[2],n[3]/s.ticks_per_beat].join(' ');}).join('\n');
  state.scoreBytes=result.bytes;
  var cached=false;
  try{localStorage.setItem('tang-online-score-v1',JSON.stringify({bytes:bytesBase64(result.bytes),evidence:onlineEvidence()}));cached=true;}catch(e){/* Storage may be unavailable; imported editor data is still valid. */}
  $('scoreInfo').textContent='已确认导入在线曲谱，'+s.notes.length+'音。'+(cached?'已缓存到此手机，断网可恢复。':'未写入持久缓存，请导出FSC1保存。')+'尚未上传到设备。';
  $('scoreTools').open=true;
  if($('scoreTools').scrollIntoView)$('scoreTools').scrollIntoView({block:'start'});
  $('onlineInfo').textContent+='\n已导入下方编辑区；'+(cached?'离线缓存已保存。':'缓存不可用，请导出保存。');
}
async function fetchOnlineScore(){
  if(onlineBusy||sourceReading)return;
  if(recordingActive()||recCapture){$('onlineInfo').textContent='请先完成录音，再下载和解析新曲谱。';return;}
  var address=$('onlineUrl').value.trim();
  try{var url=new URL(address);if(url.protocol!=='https:'||url.username||url.password)throw new Error();}
  catch(e){$('onlineInfo').textContent='请输入不含账号密码的HTTPS文件地址';return;}
  onlineBusy=true;renderAvailability();$('btnOnlineFetch').disabled=true;$('btnOnlineApply').disabled=true;
  $('onlineInfo').textContent='正在下载，最多1 MiB…';
  try{var bytes=await downloadHttps(address);await acceptScoreDocument(bytes,address,$('onlineLicense').value,true);}
  catch(error){$('onlineInfo').textContent='下载失败：'+error.message+'。检查互联网连接；网页受跨域限制时请使用Android端或本地文件。';}
  finally{onlineBusy=false;$('btnOnlineFetch').disabled=false;renderAvailability();}
}
function initOnlineScore(){
  $('btnOpenScoreImport').addEventListener('click',openScoreImport);
  $('btnScoreBrowser').addEventListener('click',function(){
    if(recordingActive()||recCapture||onlineBusy||sourceReading)return;
    if(nativeAvailable()&&typeof TangNative.openScoreBrowser==='function'){scoreBrowserOpen=true;renderAvailability();TangNative.openScoreBrowser('https://www.mutopiaproject.org/browse.html');}
    else{$('scoreBrowserState').textContent='App 内浏览需安装新版 Android App；网页端可从曲谱站下载文件后使用文件导入。';window.open('https://www.mutopiaproject.org/browse.html','_blank','noopener,noreferrer');}
  });
  $('btnSourcePrevious').addEventListener('click',function(){if(sourceReading||recordingActive()||recCapture)return;sourcePage=Math.max(0,sourcePage-1);showSourcePage();});
  $('btnSourceNext').addEventListener('click',function(){if(sourceReading||recordingActive()||recCapture)return;sourcePage++;showSourcePage();});
  $('btnSourceExport').addEventListener('click',function(){if(!onlineScore)return;var ext=onlineScore.format==='musicxml'?(onlineScore.bytes[0]===80?'mxl':'musicxml'):onlineScore.format==='midi'?'mid':'fsc';download('原谱.'+ext,onlineScore.bytes,'application/octet-stream');});
  $('btnSourceRestore').addEventListener('click',async function(){
    if(onlineBusy||sourceReading||recordingActive()||recCapture){$('onlineInfo').textContent='请先完成当前操作或录音。';return;}onlineBusy=true;renderAvailability();
    try{var raw=localStorage.getItem('tang-source-score-v1');if(!raw||raw.length>1500000)throw new Error('没有可恢复的原谱');var saved=JSON.parse(raw),bytes=base64Bytes(saved.bytes);if(P.crc32Ieee(bytes)!==saved.crc32)throw new Error('原谱缓存校验失败');await acceptScoreDocument(bytes,saved.source,saved.license,false);}catch(e){$('onlineInfo').textContent=e.message;}finally{onlineBusy=false;renderAvailability();}
  });
  $('btnOnlineExample').addEventListener('click',function(){$('onlineUrl').value=ONLINE_EXAMPLE;$('onlineLicense').value='Mutopia 2238 · Mozart KV265 Var.V · Public Domain · https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=2238';});
  $('btnOnlineFetch').addEventListener('click',fetchOnlineScore);
  $('btnOnlinePreview').addEventListener('click',previewOnlineScore);
  $('btnOnlineApply').addEventListener('click',applyOnlineScore);
  $('btnOnlineEvidence').addEventListener('click',function(){if(onlineScore&&onlinePreview)download('score_source.json',new TextEncoder().encode(JSON.stringify(onlineEvidence(),null,2)),'application/json');});
  ['onlineTrack','onlineStart','onlineEnd','onlineTranspose'].forEach(function(id){$(id).addEventListener('change',function(){previewOnlineScore();});});
  $('btnOnlineRestore').addEventListener('click',function(){try{var saved=JSON.parse(localStorage.getItem('tang-online-score-v1'));if(!saved)throw new Error('没有离线缓存');loadOnlineScore(base64Bytes(saved.bytes),saved.evidence.source,saved.evidence.license);onlineScore.originalEvidence=saved.evidence;onlineScore.fetchedAt=saved.evidence.fetched_or_imported_utc;$('onlineInfo').textContent+='\n已恢复缓存的FSC1；请重新核对当前八键配置。';}catch(error){$('onlineInfo').textContent='缓存读取失败：'+error.message;}});
  $('onlineFile').addEventListener('change',function(event){
    if(onlineBusy||sourceReading||recordingActive()||recCapture){$('onlineInfo').textContent='请先完成当前操作或录音。';return;}
    var file=event.target.files[0];if(!file)return;if(file.size>1048576){$('onlineInfo').textContent='文件超过1 MiB';return;}
    onlineBusy=true;renderAvailability();
    var reader=new FileReader();reader.onload=async function(){try{await acceptScoreDocument(new Uint8Array(reader.result),'本地文件：'+file.name,$('onlineLicense').value,true);}catch(error){$('onlineInfo').textContent=error.message;}finally{onlineBusy=false;renderAvailability();}};
    reader.onerror=function(){onlineBusy=false;renderAvailability();$('onlineInfo').textContent='本地文件读取失败';};reader.readAsArrayBuffer(file);
  });
}

function scorePlayabilityError(result){
  var reasons=[];
  if(Object.keys(result.unmapped).length)reasons.push('未映射音高 '+Object.keys(result.unmapped).join('、'));
  if(result.peak>4)reasons.push('同时 '+result.peak+' 音，超过4声部');
  result.conflicts.forEach(function(c){reasons.push(P.noteName(c.note)+'('+c.note+')同时需要 '+c.required+' 个独立键，实际只有 '+c.available+' 个');});
  if(result.guideConflicts.length)reasons.push('存在重叠同音（'+result.guideConflicts.map(function(c){return c.note+'，起始冲突刻度 '+c.at;}).join('；')+'），当前LED指引不能区分各实例；请换片段或轨道，不能靠增加同音键解决');
  return '暂不能完整练习：'+reasons.join('；')+'。未上传。';
}

function uploadScore(onComplete) {
  var done=typeof onComplete==='function'?onComplete:null;
  function early(message){$('scoreInfo').textContent=message;if(done)done(new Error(message));}
  if (state.uploading || state.scoreControlBusy){early('请等待当前曲谱操作完成。');return;}
  if(challengeLocked()){early('请先停止挑战再上传曲谱。');return;}
  if(state.keymapJob){early('请等待键位读写结束后再上传。');return;}
  if (!featureReady(2) || !state.capKnown || !state.cap.max_score_bytes || !state.cap.max_score_events) {
    early('设备当前不支持曲谱上传，或尚未报告容量。本地编辑与导出仍可使用。'); return;
  }
  var built;
  try { built = buildScoreFromText(true); }
  catch (error) { early(error.message); return; }
  state.scoreBytes = built.bytes;
  var total = built.bytes.length, chunkSize = P.SCORE_CHUNK_DATA_MAX;
  var frames = [{type:P.T.SCORE_BEGIN, body:P.packScoreBegin(total,built.crc32,built.info.tempo_bpm,built.info.notes,0),name:'开始上传'}];
  for (var offset=0; offset<total; offset+=chunkSize) {
    frames.push({type:P.T.SCORE_CHUNK, body:P.packScoreChunk(offset,built.bytes.slice(offset,offset+chunkSize)),name:'曲谱数据 '+offset});
  }
  frames.push({type:P.T.SCORE_END, body:P.packScoreEnd(built.crc32,total),name:'完成上传'});
  var completed=0,job={phase:'preflight',seq:link.seq&65535,onComplete:done};
  state.uploadJob=job;
  state.uploading=true; renderAvailability();
  function finish(message,success) {
    if(state.uploadJob!==job)return;
    state.uploadJob=null;
    state.uploading=false; renderAvailability(); $('scoreInfo').textContent=message;
    if(job.onComplete){var callback=job.onComplete;job.onComplete=null;callback(success?null:new Error(message));}
  }
  function next() {
    if(state.uploadJob!==job || job.phase==='aborting')return;
    if (completed===frames.length) {
      finish('上传完成：设备已确认全部 '+completed+' 帧，共 '+total+' 字节。',true); return;
    }
    var frame=frames[completed];
    job.phase=frame.type===P.T.SCORE_END?'commit':'data';job.seq=link.seq&65535;renderAvailability();
    $('scoreInfo').textContent=job.phase==='commit' ? '正在提交完整曲谱；提交已发送，不能取消。等待设备确认…' :
      '上传中：已确认 '+completed+' / '+frames.length+' 帧。正在发送'+frame.name+'…';
    var sent=link.sendReliable(frame.type,frame.body,frame.name,function(status,name) {
      if(state.uploadJob!==job || job.phase==='aborting')return;
      if (status!==P.AckStatus.OK) {
        finish('上传未完成：'+frame.name+'，设备结果 '+name+'。已停止发送后续数据。'); return;
      }
      completed++; next();
    });
    if (!sent) finish('连接已断开，上传未完成。');
  }
  $('scoreInfo').textContent='正在读取设备实际键位，检查曲谱；尚未发送曲谱数据…';
  readDeviceKeymap(null,null,function(error,km){
    if(state.uploadJob!==job || job.phase==='aborting')return;
    if(error){finish('上传未完成：'+error.message+'。未发送曲谱数据。');return;}
    try{
      var result=ScoreImport.analyze(P.parseScore(built.bytes).notes,km.notes);
      if(!result.playable){finish(scorePlayabilityError(result));return;}
      next();
    }catch(e){finish('上传未完成：'+e.message);}
  });
}

function buildLibraryDraft(entry,bytes,keymap){
  var preview=ScoreLibrary.exercise(entry,bytes,P,ScoreImport,keymap).result;
  if(!preview.playable)throw new Error('这份练习与当前键位不一致，请确认键位后重试。');
  loadOnlineScore(bytes,entry.source,entry.license);
  if(entry.format==='midi'){$('onlineTrack').value=entry.practice.track;$('onlineStart').value=entry.practice.start;$('onlineEnd').value=entry.practice.end;$('onlineTranspose').value=entry.practice.transpose||0;}
  applyOnlineScore();$('scoreName').value=entry.title;
  $('scoreInfo').textContent='已准备“'+entry.title+'”，尚未上传。';
}
async function prepareLibraryPractice(entry,bytes){
  if(!featureReady(2)||state.fpgaOnline!==true){buildLibraryDraft(entry,bytes,state.keymap);openConnectionGuide();return '本地草稿已准备，尚未上传。连接乐器后，再点“一键准备练习”。';}
  var job={phase:'keys',title:entry.title};state.practiceJob=job;preemptPresetPoll();renderAvailability();renderParams();
  function progress(phase,message){job.phase=phase;$('libraryPrepared').textContent=message;}
  function check(){if(state.practiceJob!==job||!link.connected())throw new Error('连接已断开，准备未完成');if(state.factoryJob||recordingActive()||recCapture)throw new Error('设备状态改变，请停止录音或恢复操作后重试');}
  function readMap(expected,revision){return new Promise(function(resolve,reject){readDeviceKeymap(expected,revision,function(error,km){
    if(error){reject(error);return;}if(expected&&(km.revision!==revision||expected.some(function(n,i){return km.notes[i]!==n;}))){reject(new Error('键位回读不一致，未上传'));return;}resolve(km);
  });});}
  try{
    progress('keys','1 / 3 · 正在读取实际八键音高…');var km=await readMap();check();
    var preview=ScoreLibrary.exercise(entry,bytes,P,ScoreImport,km.notes).result;
    if(!preview.playable){
      var expected=entry.practice.keymap.slice(),revision=(km.revision+1)&255;
      if(!confirm('此曲需要调整八键音高。\n当前：'+km.notes.map(P.noteName).join('、')+'\n改为：'+expected.map(P.noteName).join('、')+'\n将覆盖当前键位；确认修改并继续准备？'))throw new Error('保留当前键位，准备已取消');
      check();progress('keymap-write','1 / 3 · 正在应用并核对已确认的键位…');
      var marker=job.keymapWrite={phase:'write'};state.keymapJob=marker;renderAvailability();
      await new Promise(function(resolve,reject){if(!link.sendReliable(P.T.KEYMAP_SET,P.packKeymap(expected,revision),'准备练习键位',function(status,name){if(status===P.AckStatus.OK)resolve();else reject(new Error('键位未应用：'+resultLabel(status,name)));}))reject(new Error('连接已断开'));});
      km=await readMap(expected,revision);check();
    }
    buildLibraryDraft(entry,bytes,km.notes);progress('upload','2 / 3 · 核对曲谱并上传，等待设备提交确认…');
    await new Promise(function(resolve,reject){uploadScore(function(error){if(error)reject(error);else resolve();});});check();
    progress('select','3 / 3 · 正在选用已上传的练习…');
    await new Promise(function(resolve,reject){controlScore(P.ScoreCmd.LOAD,2,'选用练习',function(error){if(error)reject(error);else resolve();});});check();
    $('guideSelection').value=2;state.preparedPracticeTitle=entry.title;
    return '“'+entry.title+'”已准备完成。请松开琴键，点击“开始 / 继续”进入挑战。';
  }finally{
    if(state.keymapJob===job.keymapWrite)state.keymapJob=null;
    if(state.practiceJob===job)state.practiceJob=null;
    $('btnLibraryPrepare').textContent='一键准备练习';$('btnLibraryPrepare').disabled=!(state.scoreLibrary&&state.scoreLibrary.canPrepare());
    renderAvailability();renderParams();
  }
}

function cancelScoreUpload() {
  if(!featureReady(2) || state.scoreControlBusy)return;
  var job=state.uploadJob;
  if(job && (job.phase==='commit' || job.phase==='aborting'))return;
  if(!confirm('取消尚未完成的上传？已经生效的曲谱会保留。'))return;
  if(job){
    link.cancelRequest(job.seq);
    if(job.phase==='preflight'){
      state.keymapJob=null;state.uploadJob=null;state.uploading=false;renderAvailability();
      $('keymapMsg').textContent='已取消本次上传的键位检查。';
      $('scoreInfo').textContent='已取消上传检查；尚未向设备发送曲谱数据。';if(job.onComplete){var canceled=job.onComplete;job.onComplete=null;canceled(new Error('已取消准备，未上传曲谱'));}return;
    }
  }else{job={};state.uploadJob=job;state.uploading=true;}
  job.phase='aborting';renderAvailability();
  $('scoreInfo').textContent='已停止发送后续曲谱，正在等待设备确认取消…';
  function finished(status,name){
    if(state.uploadJob!==job)return;
    state.uploadJob=null;state.uploading=false;renderAvailability();
    $('scoreInfo').textContent=status===P.AckStatus.OK ? '取消已确认，已生效的曲谱保留。' :
      '取消未确认：'+resultLabel(status,name)+'。本页已停止上传，请重连后重新取消暂存数据。';
    if(job.onComplete){var callback=job.onComplete;job.onComplete=null;callback(new Error($('scoreInfo').textContent));}
  }
  job.seq=link.seq&65535;
  if(!link.sendReliable(P.T.SCORE_ABORT,new Uint8Array(0),'取消未完成上传',finished))finished(null,'DISCONNECTED');
}
// ------------------------------------------------------------------- 自检

/** Synthetic AUDIO_DATA payload for the self-check (8 byte head + PCM). */
function mkAudio(seq32, first, samples) {
  var body = new Uint8Array(8 + 2 * samples.length);
  var dv = new DataView(body.buffer);
  dv.setUint32(0, seq32 >>> 0, true);
  dv.setUint32(4, first >>> 0, true);
  for (var i = 0; i < samples.length; i++) {
    dv.setInt16(8 + 2 * i, samples[i], true);
  }
  return body;
}

function appSelfCheck() {
  var out = [], pass = 0, fail = 0;
  function check(cond, label) {
    if (cond) { pass++; out.push('PASS: ' + label); }
    else { fail++; out.push('FAIL: ' + label); }
  }
  check(P.crc16Check() === 0x29B1, 'CRC-16/CCITT-FALSE of "123456789" = 0x29B1');
  var f = P.encodeFrame(P.T.PING, 1, new Uint8Array([0x44, 0x33, 0x22, 0x11]));
  check(hexOf(f) === 'a5 5a 01 01 01 00 04 00 44 33 22 11 21 7e', 'PING 帧与参考向量一致');
  var p = new P.FrameParser();
  var got = [], i;
  for (i = 0; i < f.length; i++) got = got.concat(p.feed(f.slice(i, i + 1)));
  check(got.length === 1 && got[0].type_id === P.T.PING, '逐字节拆分仍能解析（拆包）');
  var bad = Uint8Array.from(f);
  bad[bad.length - 1] ^= 0xFF;
  var p2 = new P.FrameParser();
  got = p2.feed(Uint8Array.from([...bad, ...f]));
  check(p2.stats.crc_error === 1 && got.length === 1, '坏帧被丢弃且不影响下一帧（重同步）');
  var asm = new P.AudioAssembler();
  check(asm.summary().complete === true && asm.summary().frames === 0, '空录音标记为无数据');
  var km = P.parseKeymap(P.packKeymap([60, 62, 64, 65, 67, 69, 71, 72], 2));
  check(km.revision === 2 && km.notes[7] === 72, '键位表往返一致');
  var w = P.buildWav(new Uint8Array(4), 16000, 16, 1);
  check(w.length === 48 && P.parseWav(w).consistent, 'WAV 头与数据长度一致');
  // --- U1 revisions -------------------------------------------------------
  var tlv = P.parseStatusTlvs(Uint8Array.from(
    [8, 4, 0x00, 0x10, 0x00, 0x00, 9, 2, 0x00, 0x02, 10, 2, 0x00, 0x10,
     11, 2, 0x3F, 0x00, 99, 1, 0x07]));
  check(tlv.max_score_bytes === 4096 && tlv.max_score_events === 512 &&
        tlv.max_delay_samples === 4096 && tlv.supported_timbres === 0x3F,
        'STATUS TLV 8..11 解析正确');
  check(tlv.unknown_tags.length === 1 && tlv.unknown_tags[0] === 99,
        '未知 TLV 被跳过而不是猜测');
  check(P.PARAM_INFO[0x11] && P.PARAM_INFO[0x11].owner === 'FPGA→A' &&
        P.PARAM_INFO[0x26].owner === 'FPGA→B',
        'U1 §5 参数表含 0x11/0x26 且归属正确');
  check(P.paramIsProvisioning(0x07) && P.paramIsProvisioning(0x08) &&
        !P.paramWritable(0x07),
        '设备名/SSID 是 ESP 配网字符串，不做 uint32 PARAM_SET');
  check(P.paramLabel(0x03) === 'pressure_floor_q15' &&
        P.paramRangeText(0x04) === '0..512',
        '压力参数按 U1 命名并可显示范围');
  check(P.paramLabel(0x06) === 'master_gain_q15' && P.PARAM_INFO[0x06].max === 32768,
        '0x06 是 FPGA 整机主音量（0..32768），不是本地试听音量');
  check(P.ACK_REQUIRED[P.T.SCORE_CHUNK] === true &&
        P.ACK_REQUIRED[P.T.ACK] === undefined &&
        P.ACK_NEVER_REQUESTED[P.T.PARAM_RSP] === true,
        'SCORE_CHUNK 需要 ACK，ACK/参数响应类不需要');
  var ackFrame = P.encodeAck(0x0103, 0x0102, P.AckStatus.OK);
  check(hexOf(ackFrame) === 'a5 5a 01 03 03 01 03 00 02 01 00 85 15' &&
        (ackFrame[3] & 0x80) === 0,
        'ACK 帧与参考向量一致，且从不带 ACK 请求位');
  var dupAsm = new P.AudioAssembler();
  dupAsm.push({ payload: mkAudio(0, 0, [1, 2, 3, 4]) });
  dupAsm.push({ payload: mkAudio(1, 4, [5, 6]) });
  var lenBefore = dupAsm.toPcmBytes().length;
  dupAsm.push({ payload: mkAudio(1, 4, [5, 6]) });
  var dupSum = dupAsm.summary();
  check(dupAsm.toPcmBytes().length === lenBefore && dupSum.duplicated_frames === 1,
        '重复音频帧不会加长 WAV（按唯一下标计数）');
  check(dupSum.replayed_samples === 2, '重复采样被单独计数');
  var shortAsm = new P.AudioAssembler();
  shortAsm.push({ payload: mkAudio(0, 0, [1, 2, 3]) });
  check(shortAsm.toPcmBytes().length === 6,
        '末包不足 250 采样时按实际长度收尾');
  var threw = false;
  try {
    P.packScore('x', 120, [[0, 60, 100, 10]], 480, { maxBytes: 8, maxEvents: 512 });
  } catch (e) { threw = /容量/.test(e.message); }
  check(threw, '超出设备容量的曲谱在本地被拒绝');
  check(P.crc32Check() === 0xCBF43926, 'CRC-32/IEEE of "123456789" = 0xCBF43926');
  var cont = P.buildScoreContainer({ name: 'scale', tempoBpm: 120, ticksPerBeat: 480,
    notes: [{ deltaTicks: 0, note: 60, velocity: 100, durationTicks: 480 }] });
  check(cont.length === 25 && String.fromCharCode(cont[0], cont[1], cont[2], cont[3]) === 'FSC1' &&
        cont[12] === 5 && cont[13] === 0,
        'FSC1 容器：14B 头 + 名字 + 6B/事件');
  var beginPl = P.packScoreBegin(cont.length, P.crc32Ieee(cont), 120, 1, 0);
  check(beginPl.length === 12 && P.packScoreEnd(P.crc32Ieee(cont), cont.length).length === 8 &&
        P.packScoreChunk(0, cont).length === cont.length + 4,
        'SCORE_BEGIN 12B / SCORE_END 8B / SCORE_CHUNK = u32 偏移 + 数据');
  check((P.encodeFrame(P.T.SCORE_BEGIN, 3, beginPl, true)[3] & 0x80) !== 0 &&
        (P.encodeFrame(P.T.SCORE_END, 4, P.packScoreEnd(1, 1), true)[3] & 0x80) !== 0,
        '曲谱上传三帧都请求 ACK');
  out.push('');
  out.push(pass + ' passed, ' + fail + ' failed');
  out.push('APP_SELF_CHECK_RESULT: ' + (fail ? 'FAIL' : 'PASS'));
  $('log').textContent += out.join('\n') + '\n';
  var el = $('log');
  el.scrollTop = el.scrollHeight;
  return fail === 0;
}

// --------------------------------------------------------------------- init

function initTabs() {
  var btns = $('tabs').getElementsByTagName('button');
  $('tabs').setAttribute('role','tablist');
  function activate(button) {
    state.activeTab=button.dataset.tab;
    if(state.activeTab==='score')state.challenge.nextAt=0;
    for (var j=0;j<btns.length;j++) {
      var active=btns[j]===button;
      btns[j].className=active?'active':'';
      btns[j].setAttribute('aria-selected',String(active));
      btns[j].setAttribute('tabindex',active?'0':'-1');
      $('tab-'+btns[j].dataset.tab).className=active?'tab active':'tab';
    }
    if(state.activeTab==='score'&&state.scoreLibrary)state.scoreLibrary.resize();
  }
  for (var i = 0; i < btns.length; i++) {
    btns[i].id='nav-'+btns[i].dataset.tab;
    btns[i].setAttribute('role','tab');
    btns[i].setAttribute('aria-controls','tab-'+btns[i].dataset.tab);
    var panel=$('tab-'+btns[i].dataset.tab);
    panel.setAttribute('role','tabpanel');panel.setAttribute('aria-labelledby',btns[i].id);
    btns[i].addEventListener('click',function(){activate(this);});
    btns[i].addEventListener('keydown',function(event){
      var index=Array.prototype.indexOf.call(btns,this),next=index;
      if(event.key==='ArrowRight')next=(index+1)%btns.length;
      else if(event.key==='ArrowLeft')next=(index+btns.length-1)%btns.length;
      else if(event.key==='Home')next=0;else if(event.key==='End')next=btns.length-1;else return;
      event.preventDefault();activate(btns[next]);btns[next].focus();
    });
  }
  activate(btns[0]);
}

// Restore only settings supported by the current protocol. No global reset,
// Wi-Fi erasure, user-file deletion or invented PARAM_SET(255) is involved.
var FACTORY_KEYMAP=[60,62,64,65,67,69,71,72];
var FACTORY_PARAM_IDS=[32,33,34,35,36,37,38,1,3,4,12,13,16,17,18,5,6];
function factoryExchange(job,type,payload,label,responseType){
  return new Promise(function(resolve,reject){
    if(state.factoryJob!==job){reject(new Error('恢复操作已结束'));return;}
    var wait={seq:link.seq&65535,type:responseType,id:payload[0],resolve:resolve,reject:reject};job.wait=wait;
    if(!link.sendReliable(type,payload,label,function(status,name){
      if(job.wait!==wait)return;
      if(status!==P.AckStatus.OK){job.wait=null;reject(new Error(label+'：'+resultLabel(status,name)));}
      else if(!responseType){job.wait=null;resolve();}
    })&&job.wait===wait){job.wait=null;reject(new Error('连接已断开'));}
  });
}
[P.T.PARAM_RSP,P.T.KEYMAP_RSP,P.T.STATUS].forEach(function(type){link.on(type,function(frame){
  var job=state.factoryJob,wait=job&&job.wait;
  if(!wait||wait.seq!==frame.seq||wait.type!==type||(type===P.T.PARAM_RSP&&frame.payload[0]!==wait.id))return;
  job.wait=null;wait.resolve(frame);
});});
async function restoreFactorySettings(){
  var target=$('factoryResetMsg');
  if(state.factoryJob)return;
  if(!link.connected()||state.fpgaOnline!==true){target.textContent='请先连接并读取FPGA状态。';return;}
  if(recordingActive()||recCapture){target.textContent='请先停止录音并等待保存完成，再恢复。';return;}
  if(state.practiceJob||state.uploading||state.scoreControlBusy||state.keymapJob||state.paramJob||state.paramScan||presetControlBusy()){
    target.textContent='请等待当前练习准备或读写操作完成，再恢复。';return;
  }
  if(!(state.fpgaCaps&2)||!(state.fpgaCaps&4)){target.textContent='当前设备未声明所需的曲谱与键位能力，未恢复。';return;}
  var factoryIds=FACTORY_PARAM_IDS.concat((state.fpgaCaps&64)?[42]:[]);
  if(!confirm('恢复'+factoryIds.length+'项演奏参数及八键默认音高，并停止挑战/指引。录音、已保存曲谱和网络配置会保留。\n请先关闭按键保持，松开全部琴键与压力片，等尾音结束，并在恢复期间不要操作板载按键或旋钮。'))return;
  preemptPresetPoll();stopChallengeCollection('正在恢复出厂演奏设置');
  var job={completed:0,wait:null};state.factoryJob=job;renderAvailability();renderParams();
  function progress(label){target.textContent='正在恢复：'+label+'（已核对 '+job.completed+' / '+(factoryIds.length+1)+' 项）';}
  async function request(type,bytes,label,response){progress(label);return factoryExchange(job,type,bytes,label,response);}
  async function readParam(id){var frame=await request(P.T.PARAM_GET,P.packParamGet(id),'核对 '+P.paramLabel(id),P.T.PARAM_RSP);var r=P.parseParamRsp(frame.payload);if(r.state!==P.AckStatus.OK)throw new Error(P.paramLabel(id)+' 未实现或未确认');return r.value;}
  async function status(){var frame=await request(P.T.STATUS_REQ,new Uint8Array(0),'读取测量状态',P.T.STATUS);var tlv=P.parseStatusTlvs(frame.payload);if(tlv.truncated||tlv.tags[P.TLV.LINK_UP]!==1)throw new Error('FPGA状态未完整同步');return tlv;}
  function idle(tlv){
    var rec=tlv.tags[P.TLV.REC_STATE],engine=tlv.records.find(function(r){return r.id===P.TLV.ENGINE_STATE;});
    if(rec===P.RecState.RECORDING||rec===P.RecState.OVERFLOW)throw new Error('设备正在录音，请先停止');
    if(!engine||!engine.valid||engine.length!==4)throw new Error('尚未取得有效音频引擎状态，请读取状态后重试');
    if(engine.value&255)throw new Error('仍有活跃声部，请关闭按键保持并松开全部琴键，等尾音结束后重试');
  }
  try{
    var initial=await status();idle(initial);
    if(initial.max_delay_samples===null||initial.max_delay_samples<P.PARAM_INFO[35].def)throw new Error('设备未支持默认2400采样延迟，未改写参数');
    await request(P.T.SCORE_CTRL,P.packScoreCtrl(P.ScoreCmd.STOP,0),'停止挑战与指引');state.challenge.locked=false;
    await request(P.T.SCORE_CTRL,P.packScoreCtrl(P.ScoreCmd.LOAD,0),'选回内置曲1');
    for(var i=0;i<factoryIds.length;i++){
      var id=factoryIds[i],value=P.PARAM_INFO[id].def;
      await request(P.T.PARAM_SET,P.packParamSet(id,value),'恢复 '+P.paramLabel(id));
      if(await readParam(id)!==value)throw new Error(P.paramLabel(id)+' 回读不一致，请停止板载操作后重试');
      job.completed++;
    }
    await request(P.T.KEYMAP_SET,P.packKeymap(FACTORY_KEYMAP,0),'恢复C大调八键');
    var keys=P.parseKeymap((await request(P.T.KEYMAP_GET,new Uint8Array(0),'核对八键音高',P.T.KEYMAP_RSP)).payload);
    if(keys.revision!==0||FACTORY_KEYMAP.some(function(n,k){return keys.notes[k]!==n;}))throw new Error('八键回读不一致');
    job.completed++;
    // Verify the final settings as a whole, including edits made from the panel
    // while the earlier per-parameter checks were running.
    for(var k=0;k<factoryIds.length;k++)if(await readParam(factoryIds[k])!==P.PARAM_INFO[factoryIds[k]].def)throw new Error('最终参数已被改动，请停止板载操作后重试');
    var final=await status();idle(final);
    var ui=final.tags[P.TLV.UI_STATE];if(ui!==undefined&&((ui&192)||((ui>>>4)&3)!==0))throw new Error('曲谱状态已变化，请停止板载操作后重试');
    state.keymap=FACTORY_KEYMAP.slice();$('keymapRev').value=0;renderKeymap();$('guideSelection').value=0;
    state.preset.id=255;state.preset.readAt=0;
    target.textContent='恢复完成，'+factoryIds.length+'项参数与8键音高已回读核对。当前为正弦、效果关闭，可进行测量。';log(target.textContent);
  }catch(error){target.textContent='恢复未完成：'+error.message+'。已核对 '+job.completed+' 项；请重试或读取当前状态，不能按已恢复状态测量。';log(target.textContent);}
  finally{state.factoryJob=null;renderAvailability();renderParams();}
}

function wifiConfigCommand(ssid,password){
  var encoder=new TextEncoder(),s=encoder.encode(ssid),p=encoder.encode(password);
  if(!s.length||s.length>32)throw new Error('Wi-Fi 名称须为 1–32 个 UTF-8 字节');
  if(p.length&&(p.length<8||p.length>64||(p.length===64&&!/^[0-9a-fA-F]{64}$/.test(password))))throw new Error('密码须为 8–63 个字节；开放网络请留空');
  if(ssid.indexOf('\u0000')>=0||password.indexOf('\u0000')>=0)throw new Error('名称或密码含无效字符');
  function hex(b){return Array.prototype.map.call(b,function(v){return v.toString(16).padStart(2,'0');}).join('');}
  return 'wifi2='+hex(s)+':'+hex(p);
}
function readLanNetwork(command){
  return new Promise(function(resolve,reject){
    if(!link.ws||link.ws.kind!=='ble'||link.ws.readyState!==1){reject(new Error('请先点顶部“连接乐器 → 蓝牙控制”，连接后再操作。'));return;}
    var ticket=++nativeCounter,timer=setTimeout(function(){delete nativeNetworkJobs[ticket];reject(new Error('蓝牙网络查询超时，请重试'));},6000);
    nativeNetworkJobs[ticket]={resolve:resolve,reject:reject,timer:timer};
    if(command===undefined)TangNative.networkRead(link.ws.id,ticket);else TangNative.networkConfigure(link.ws.id,ticket,command);
  });
}
function initLanConnection(){
  if(!$('lanSetup'))return;
  if(!nativeAvailable()||typeof TangNative.networkRead!=='function'){$('lanSetup').className='hidden';return;}
  var lanAddress=null,job=0;
  async function scan(token,remaining){
    if(token!==job)return;
    var net=await readLanNetwork();if(token!==job)return;
    if(net.error)throw new Error('设备未接受配置：'+net.error);
    if(net.connected&&/^(?:\d{1,3}\.){3}\d{1,3}$/.test(net.ip)){
      lanAddress='ws://'+net.ip+'/ws';$('wsUrl').value=lanAddress;
      try{localStorage.setItem('tang-device-ws-v1',lanAddress);}catch(e){}
      $('lanState').textContent='乐器已连接 '+net.sta+'（'+net.ip+'）。确认手机在同一 Wi-Fi 后，点“连接局域网”。';$('btnLanConnect').disabled=false;return;
    }
    if(!remaining)throw new Error('尚未取得局域网地址，请检查 2.4 GHz 网络和密码，再点“查找局域网地址”。');
    $('lanState').textContent='乐器正在连接 Wi-Fi，请稍候…';
    setTimeout(function(){scan(token,remaining-1).catch(showError);},2000);
  }
  function showError(e){$('lanState').textContent=e.message;}
  $('btnLanConfigure').addEventListener('click',async function(){
    if(recordingActive()||recCapture){showError(new Error('请先停止录音再配置网络'));return;}
    var token=++job;lanAddress=null;$('btnLanConnect').disabled=true;
    try{var command=wifiConfigCommand($('lanSsid').value,$('lanPassword').value);$('lanPassword').value='';$('lanState').textContent='正在提交网络配置…';await readLanNetwork(command);await scan(token,20);}catch(e){showError(e);}
  });
  $('btnLanStatus').addEventListener('click',function(){scan(++job,0).catch(showError);});
  $('btnLanConnect').addEventListener('click',async function(){
    if(!lanAddress)return;
    job++;if(link.connected()){link.close();setLink(false,'切换到局域网');}
    $('wsUrl').value=lanAddress;await doConnect(lanAddress);
    $('lanState').textContent=link.connected()?'已通过局域网连接，在线曲谱和录音可同时使用。':'局域网连接未成功，请确认手机与乐器同网、路由器未开启设备隔离。';
  });
}

function init() {
  initTabs();
  initConnectionGuide();
  $('btnFactoryReset').addEventListener('click',restoreFactorySettings);
  if(typeof RecordingLibrary!=='undefined')state.recordingLibrary=RecordingLibrary.init({native:nativeAvailable()&&typeof TangNative.recordingBegin==='function'?TangNative:null,encode:bytesBase64});
  initOnlineScore();
  if(typeof ScoreLibrary!=='undefined'&&typeof ScoreCatalog!=='undefined'){
    state.scoreLibrary=ScoreLibrary.init({catalog:ScoreCatalog,codec:P,importer:ScoreImport,
      download:downloadHttps,keymap:function(){return state.keymap.slice();},
      beforeRead:function(){if(recordingActive()||recCapture)throw new Error('曲谱已保留，录音结束后显示谱面。');},
      readingBusy:function(){return recordingActive()||!!recCapture;},
      beforeSelect:function(){if(state.practiceJob)throw new Error('正在准备“'+state.practiceJob.title+'”，请等待完成或断开连接后重试。');},
      prepare:function(entry,bytes){
        if(challengeLocked())throw new Error('请先停止当前挑战，再准备新练习。');
        if(state.practiceJob||state.factoryJob||recordingActive()||recCapture||state.uploading||state.scoreControlBusy||state.keymapJob||state.paramJob||state.paramScan||presetControlBusy()||onlineBusy)throw new Error('请先完成当前操作或停止录音。');
        return prepareLibraryPractice(entry,bytes);
      }});
  }
  initPost03();
  renderKeymap();
  renderParams();
  renderCapacity();
  updateRecStats();
  setLink(false, '未连接');
  setSource(null, null);
  renderLinkCounters(link);
  $('paramFilter').addEventListener('change',renderParams);

  var def = (location.protocol === 'http:' || location.protocol === 'https:')
    ? ((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws')
    : 'ws://127.0.0.1:8177/ws';
  if(nativeAvailable())def='ws://192.168.4.1/ws';
  if(nativeAvailable())try{def=localStorage.getItem('tang-device-ws-v1')||def;}catch(e){}
  $('wsUrl').value = def;
  initLanConnection();
  $('btnBleConnect').className=nativeAvailable() ? '' : 'hidden';
  $('btnBleConnect').addEventListener('click',function(){connectVia('ble://instrument');});
  $('protoName').textContent = P.PROTOCOL_NAME;
  $('footVer').textContent = P.VER;

  $('btnPing').addEventListener('click', pingDevice);
  $('btnHello').addEventListener('click', function () {
    resyncDevice();
  });
  $('btnStatus').addEventListener('click', requestDeviceStatus);
  $('btnDevStats').addEventListener('click', function () {
    $('stDevCrc').textContent='查询中…';
    link.sendReliable(P.T.STATS_REQ,new Uint8Array(0),'设备统计',function(status,name){
      if(status!==P.AckStatus.OK)$('stDevCrc').textContent='查询未完成：'+name;
    });
  });

  $('btnKeymapGet').addEventListener('click', function () {
    if(!state.keymapJob) readDeviceKeymap();
  });
  $('btnKeymapSet').addEventListener('click', function () {
    var rev = Number($('keymapRev').value);
    try {
      if(state.keymapJob) return;
      if(challengeLocked())throw new Error('本局已锁定键位，请先停止挑战。');
      if (!Number.isInteger(rev) || rev<0 || rev>255 || state.keymap.some(function(n){return !Number.isInteger(n);})) throw new Error('音高须为0～127整数，版本号须为0～255整数');
      var payload = P.packKeymap(state.keymap, rev);
      var expected=state.keymap.slice();state.keymapJob={phase:'write'};renderAvailability();
      $('keymapMsg').textContent = '已发送，等待设备 ACK…';
      var sent=link.sendReliable(P.T.KEYMAP_SET, payload, 'KEYMAP_SET', function (status, name) {
        if(status===P.AckStatus.OK) readDeviceKeymap(expected,rev);
        else finishKeymapFailure('写入未确认：'+name+'；请读取设备键位核实。');
      });
      if(!sent) finishKeymapFailure('写入未确认：未连接');
    } catch (e) { $('keymapMsg').textContent = '★ ' + e.message; }
  });
  $('btnKeymapDefaults').addEventListener('click', function () {
    state.keymap = [60, 62, 64, 65, 67, 69, 71, 72];
    renderKeymap();
    $('keymapMsg').textContent = '本地草稿已恢复默认，尚未写入设备。';
  });

  $('btnParamGetAll').addEventListener('click', function () {
    queryDeviceParams();
  });

  $('btnScoreBuild').addEventListener('click', function () {
    try {
      var b = buildScoreFromText();
      state.scoreBytes = b.bytes;
      $('scoreInfo').textContent = 'FSC1 已生成：' + JSON.stringify(b.info) +
        '\n前 24 字节：' + hexOf(b.bytes, 24) +
        '\nCRC-32/IEEE：0x' + b.crc32.toString(16).toUpperCase().padStart(8, '0') +
        '（上传时写进 SCORE_BEGIN / SCORE_END）' +
        '\nCRC-16（整块，仅作校验参考）：0x' +
        P.crc16(b.bytes).toString(16).padStart(4, '0');
      log('生成曲谱 ' + b.info.name + '，' + b.info.notes + ' 个音符，' + b.bytes.length + ' 字节');
    } catch (e) { $('scoreInfo').textContent = '★ ' + e.message; }
  });
  $('btnScoreUpload').addEventListener('click', uploadScore);
  $('btnScoreSave').addEventListener('click', function () {
    try {
      var built=buildScoreFromText();state.scoreBytes=built.bytes;
      download(built.info.name+'.fsc',built.bytes,'application/octet-stream');
      $('scoreInfo').textContent='已导出本地曲谱：'+built.info.notes+'个音符，'+built.bytes.length+'字节。尚未上传到设备。';
    } catch(error) {$('scoreInfo').textContent=error.message;}
  });
  $('scoreFile').addEventListener('change', function (ev) {
    var file = ev.target.files[0];
    if (!file) return;
    if(file.size>P.BOARD_MAX_SCORE_BYTES){$('scoreInfo').textContent='文件超过本地曲谱容量上限'+P.BOARD_MAX_SCORE_BYTES+'字节。';return;}
    var reader = new FileReader();
    reader.onerror=function(){$('scoreInfo').textContent='文件读取失败，请重新选择曲谱文件。';};
    reader.onload = function () {
      var bytes = new Uint8Array(reader.result);
      try {
        var parsed = P.parseScore(bytes);
        state.scoreBytes = bytes;
        $('scoreName').value = parsed.name;
        $('scoreTempo').value = parsed.tempo_bpm;
        $('scoreTpb').value = parsed.ticks_per_beat;
        var lines = [], cursor = 0;
        parsed.notes.forEach(function (n) {
          cursor += n[0];
          lines.push((cursor / parsed.ticks_per_beat).toFixed(3) + ' ' + n[1] + ' ' + n[2] +
            ' ' + (n[3] / parsed.ticks_per_beat).toFixed(3));
        });
        $('scoreText').value = lines.join('\n');
        $('scoreInfo').textContent = '已导入 ' + file.name + '：' + parsed.notes.length +
          ' 个音符，速度 ' + parsed.tempo_bpm + ' BPM';
      } catch (e) { $('scoreInfo').textContent = '★ 不是合法的 FSC1：' + e.message; }
    };
    reader.readAsArrayBuffer(file);
  });
  $('btnScorePlay').addEventListener('click', function () {
    controlScore(P.ScoreCmd.PLAY,0,'开始 / 继续指引');
  });
  $('btnScoreSelect').addEventListener('click', function () {
    var selected=Number($('guideSelection').value);
    if(!Number.isInteger(selected)||selected<0||selected>2)return;
    controlScore(P.ScoreCmd.LOAD,selected,'选用'+['内置曲1','内置曲2','上传曲谱'][selected]+'并归零');
  });
  $('btnScorePause').addEventListener('click', function () {
    controlScore(P.ScoreCmd.PAUSE,0,'暂停指引');
  });
  $('btnScoreStop').addEventListener('click', function () {
    controlScore(P.ScoreCmd.STOP,0,'停止指引并归零');
  });
  $('btnScoreAbort').addEventListener('click', cancelScoreUpload);

  $('btnRecStart').addEventListener('click', async function () {
    if(recCapture||state.recordingReady===false||!featureReady(1)||onlineBusy||sourceReading||scoreBrowserOpen)return;
    var capture=recCapture={phase:'preparing'};$('recState').textContent='正在准备录音文件…';renderAvailability();
    try{var opts=state.recordingLibrary?await state.recordingLibrary.begin($('recPrefix').value.trim()||('演奏 '+stamp()),state.source):{};
      if(recCapture!==capture)return;
      state.rec=new P.AudioAssembler(opts);state.recSaved=false;capture.phase='starting';updateRecStats();
      if(capture.cancelled){finishRecording(true);return;}
    }catch(e){recCapture=null;$('recState').textContent=e.message;renderAvailability();return;}
    deviceControl(1,P.T.REC_CTRL,P.packRecCtrl(P.RecCmd.START),'开始录音','recState',function(){
      if(recCapture!==capture || capture.phase==='saving')return;
      capture.phase='recording';updateRecStats();renderAvailability();
      $('recState').textContent='设备已确认开始，等待音频数据';
    },function(){if(recCapture===capture)finishRecording(true);});
  });
  $('btnRecStop').addEventListener('click', function () {
    if(recCapture && recCapture.phase==='preparing'){
      recCapture.cancelled=true;$('recState').textContent='正在取消录音准备，尚未启动设备录音。';return;
    }
    deviceControl(1,P.T.REC_CTRL,P.packRecCtrl(P.RecCmd.STOP),'停止录音','recState',
      function () {
        state.recordingRequested=false;state.recState=P.RecState.STOPPED;
        // U1 §4: STOP flushes the tail — the final audio packet may be shorter
        // than 250 samples, and late AUDIO_GAP reports must be counted too.
        var f = state.rec.flush();
        updateRecStats();
        settleRecording();
        log('设备已确认停止录音' +
            '；尾部已冲洗：共 ' + f.tail_samples + ' 个唯一采样' +
            (f.unbacked_gap_samples ? '，另有 ' + f.unbacked_gap_samples +
              ' 个缺口采样未补齐（按零补齐计数）' : ''));
      });
  });
  $('btnRecReset').addEventListener('click', function () {
    deviceControl(1,P.T.REC_CTRL,P.packRecCtrl(P.RecCmd.RESET),'复位设备录音','recState',function(){state.recordingRequested=false;state.recState=P.RecState.IDLE;settleRecording();renderAvailability();});
  });
  $('btnRecClear').addEventListener('click', function () {
    state.rec = new P.AudioAssembler();
    updateRecStats();
    log('已清空本地录音缓冲');
  });
  $('btnRecDownload').addEventListener('click', function () {
    if(recCapture){$('recState').textContent='请先停止录音，等待自动保存完成。';return;}
    if(state.recordingLibrary){state.recordingLibrary.exportLatest().catch(function(e){$('recState').textContent=e.message;});return;}
    var s = state.rec.summary();
    if (!s.frames) { alert('还没有收到音频数据'); return; }
    var prefix = $('recPrefix').value.trim();
    if (state.source === 'simulated') prefix = 'simulated_' + prefix;
    var name = prefix + 'rec_' + stamp() + '.wav';
    try { download(name, state.rec.toWav(), 'audio/wav'); }
    catch(error) { $('recState').textContent=error.message;log(error.message);return; }
    log('已生成 ' + name + '：' + JSON.stringify(s));
    if (!s.complete) {
      log('★ 该录音有 ' + s.gap_events + ' 处缺口，已按零补齐 ' +
          s.inserted_silence_samples + ' 个采样；不得当作连续录音。');
    }
  });

  $('btnLbApply').addEventListener('click', function () {
    var mode = parseInt($('lbMode').value, 10);
    var len = parseInt($('lbLen').value, 10) || 508;
    var fps = parseInt($('lbFps').value, 10) || 64;
    link.sendReliable(P.T.LOOPBACK_CTRL, P.packLoopbackCtrl(mode, len, fps), 'LOOPBACK_CTRL');
    state.lb.frames = 0; state.lb.bytes = 0; state.lb.t0 = null; state.lb.t1 = null;
    state.lb.seqs = new P.SeqTracker();
    updateLoopback();
  });
  $('btnLbEchoOnce').addEventListener('click', sendLoopbackOnce);
  $('btnLbReset').addEventListener('click', function () {
    state.lb.frames = 0; state.lb.bytes = 0; state.lb.t0 = null; state.lb.t1 = null;
    state.lb.seqs = new P.SeqTracker();
    updateLoopback();
    log('链路统计已清零');
  });

  $('btnLogClear').addEventListener('click', function () { $('log').textContent = ''; });
  $('btnLogExport').addEventListener('click',function(){download('tang-log-'+stamp()+'.txt',new TextEncoder().encode($('log').textContent),'text/plain;charset=utf-8');});
  $('btnSelfCheck').addEventListener('click', function () {
    var ok = appSelfCheck();
    if (!ok) alert('App 自检失败，详见日志');
  });

  log('App 已就绪。协议 ' + P.PROTOCOL_NAME + ' v' + P.VER + '。');
  log('录音可使用“ESP热点直连”；安卓App也可选择蓝牙控制或局域网连接。控制台版本2026.11.01-r33。');
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', init);
} else {
  init();
}
