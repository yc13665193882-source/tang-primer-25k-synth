/* C-COMM/1 browser codec — hand port of sim/c_comm/c_comm_proto.py.
 *
 * The Python module is the reference implementation; the byte-level host test
 * (sim/c_comm/test_c_comm_protocol.py) and the Node test
 * (sim/c_comm/test_c_comm_app_js.mjs) must both pass on the same wire format.
 * Works as a plain <script> (window.CComm) and as a CommonJS module (Node).
 */
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.CComm = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  var PROTOCOL_NAME = 'C-COMM/1';
  var VER = 0x01;
  var SOF = [0xA5, 0x5A];
  var HEADER_LEN = 8;
  var CRC_LEN = 2;
  var MAX_PAYLOAD = 512;
  var ACK_FLAG = 0x80;
  var ACK_TIMEOUT_MS = 50;
  var ACK_RETRIES = 3;
  var AUDIO_SAMPLES_PER_FRAME = 250;
  var AUDIO_FRAMES_PER_SECOND = 64;
  var AUDIO_RATE_HZ = 16000;
  var SCORE_MAGIC = 'FSC1';
  var SCORE_VERSION = 1;                 // FSC1 header version byte
  var SCORE_HEADER_LEN = 14;
  var TICKS_PER_BEAT_DEFAULT = 480;
  var SCORE_NAME_MAX = 47;               // bytes, UTF-8 encoded (U1 §4)
  //: FSC1 as a *format* can describe up to 4096 events; this board's first
  //: version is smaller. The device advertises the real numbers in STATUS
  //: TLV 8/9 and the App must use those, never these (U1 §4).
  var SCORE_EVENTS_FORMAT_MAX = 4096;
  var BOARD_MAX_SCORE_BYTES = 4096;
  var BOARD_MAX_SCORE_EVENTS = 512;
  var SCORE_BPM_MIN = 20;
  var SCORE_BPM_MAX = 300;
  var SCORE_PPQ_MIN = 24;
  var SCORE_PPQ_MAX = 960;
  var AUDIO_SAMPLES_PER_FRAME_MAX = 250; // a final packet may be shorter
  var WAV_HEADER_LEN = 44;

  var T = {
    PING: 0x01, PONG: 0x02, ACK: 0x03, NACK: 0x04, HELLO: 0x05, HELLO_ACK: 0x06,
    STATUS_REQ: 0x10, STATUS: 0x11, LOG: 0x12, ERROR: 0x13,
    KEYMAP_SET: 0x20, KEYMAP_GET: 0x21, KEYMAP_RSP: 0x22,
    PARAM_SET: 0x23, PARAM_GET: 0x24, PARAM_RSP: 0x25, PARAM_RESULT: 0x26,
    SCORE_BEGIN: 0x40, SCORE_CHUNK: 0x41, SCORE_END: 0x42, SCORE_CTRL: 0x43,
    SCORE_STATUS: 0x44, SCORE_ABORT: 0x45, CHALLENGE_GET: 0x46, CHALLENGE_RSP: 0x47,
    REC_CTRL: 0x60, REC_STATUS: 0x61, AUDIO_DATA: 0x62, AUDIO_GAP: 0x63,
    WAV_INFO: 0x64,
    LOOPBACK_CTRL: 0x70, LOOPBACK_DATA: 0x71, STATS_REQ: 0x72, STATS_RSP: 0x73
  };
  var TYPE_NAMES = {};
  Object.keys(T).forEach(function (k) { TYPE_NAMES[T[k]] = k; });

  /** STATUS TLV tags. 1..7 are the pre-U1 set; 8..11 are new in U1 §4. */
  var TLV = {
    LINK_UP: 1, FPGA_FW: 2, KEYMAP_REV: 3, SCORE_LOADED: 4, REC_STATE: 5,
    RX_DROPPED: 6, UART_BAUD: 7,
    MAX_SCORE_BYTES: 8, MAX_SCORE_EVENTS: 9, MAX_DELAY_SAMPLES: 10,
    SUPPORTED_TIMBRES: 11, PANEL_STATE: 12, SCORE_GUIDE: 13, ENGINE_STATE: 14, UI_STATE: 15
  };
  /** Ids this build knows about, so a tag it merely does not interpret is not
   *  reported as "unknown" alongside tags that really are new. */
  var TLV_KNOWN = {};
  for (var _k in TLV) {
    if (Object.prototype.hasOwnProperty.call(TLV, _k)) TLV_KNOWN[TLV[_k]] = true;
  }

  /** Types whose successful handling must be confirmed with an ACK frame.
   *  U1 §3 adds SCORE_CHUNK: losing one chunk must not force a whole re-upload. */
  var ACK_REQUIRED = {};
  [T.HELLO, T.KEYMAP_SET, T.PARAM_SET, T.SCORE_BEGIN, T.SCORE_CHUNK, T.SCORE_END,
   T.SCORE_CTRL, T.SCORE_ABORT, T.REC_CTRL, T.LOOPBACK_CTRL]
    .forEach(function (t) { ACK_REQUIRED[t] = true; });

  /** U1 §3: these must never ask for an ACK, or ACK-of-ACK loops appear. */
  var ACK_NEVER_REQUESTED = {};
  [T.ACK, T.NACK, T.HELLO_ACK, T.PONG, T.STATUS, T.PARAM_RSP, T.PARAM_RESULT,
   T.AUDIO_DATA, T.AUDIO_GAP, T.REC_STATUS, T.WAV_INFO, T.SCORE_STATUS, T.LOG,
   T.ERROR, T.STATS_RSP, T.CHALLENGE_RSP].forEach(function (t) { ACK_NEVER_REQUESTED[t] = true; });

  var AckStatus = {
    OK: 0x00, STALE_SEQ: 0x01, DUPLICATE: 0x02, BAD_PAYLOAD: 0x03,
    UNSUPPORTED: 0x04, PENDING: 0x05, BUSY: 0x06, INTERNAL: 0x07
  };
  var ACK_STATUS_NAME = {};
  Object.keys(AckStatus).forEach(function (k) { ACK_STATUS_NAME[AckStatus[k]] = k; });

  var RecCmd = { STOP: 0x00, START: 0x01, INFO: 0x02, RESET: 0x03 };
  var RecState = { IDLE: 0x00, RECORDING: 0x01, STOPPED: 0x02, OVERFLOW: 0x03 };
  var REC_STATE_NAME = {};
  Object.keys(RecState).forEach(function (k) { REC_STATE_NAME[RecState[k]] = k; });
  var ScoreCmd = { LOAD: 0x00, PLAY: 0x01, PAUSE: 0x02, STOP: 0x03 };
  var LoopMode = { OFF: 0x00, ECHO: 0x01, GENERATE: 0x02 };

  // -------------------------------------------------------------- parameters
  // U1 §5 parameter table. The *ids* and the Python port's key names stay
  // untouched (c_comm.js is a byte-exact port of sim/c_comm/c_comm_proto.py);
  // U1's published names 03/04 are exposed through PARAM_ALIAS so the App can
  // label them truthfully without diverging from the reference on the wire.
  var PARAM_ID = {
    debounce_ms: 0x01, keymap_rev: 0x02, expression_min_gain_q15: 0x03,
    expression_deadzone: 0x04, timbre: 0x05, master_gain_q15: 0x06,
    ble_name: 0x07, wifi_ssid: 0x08, record_rate_hz: 0x09, record_bits: 0x0A,
    record_channels: 0x0B, score_tempo_scale: 0x0C, led_brightness: 0x0D,
    // U1 §5 additions: published ids the FPGA side has not wired up yet.
    bend_cents_q8: 0x10, vibrato_depth_cents_q8: 0x11, vibrato_rate_millihz: 0x12,
    fx_mode: 0x20, wet_q15: 0x21, feedback_q15: 0x22, delay_samples: 0x23,
    chorus_depth_q8: 0x24, chorus_rate_millihz: 0x25, reverb_preset: 0x26,
    scene_id: 0x27, configuration_revision: 0x28, scene_status: 0x29, key_hold: 0x2A
  };
  var PARAM_NAME = {};
  Object.keys(PARAM_ID).forEach(function (k) { PARAM_NAME[PARAM_ID[k]] = k; });
  /** U1 §5 names, where they differ from the Python port's legacy key names. */
  var PARAM_ALIAS = { 0x03: 'pressure_floor_q15', 0x04: 'pressure_deadzone' };

  //: Still owned by the FPGA side and not wired up yet -> PENDING, never "OK".
  var FPGA_PARAMS = {};
  ['debounce_ms', 'expression_min_gain_q15', 'expression_deadzone', 'timbre',
   'score_tempo_scale', 'master_gain_q15', 'led_brightness',
   'bend_cents_q8', 'vibrato_depth_cents_q8', 'vibrato_rate_millihz',
   'fx_mode', 'wet_q15', 'feedback_q15', 'delay_samples',
   'chorus_depth_q8', 'chorus_rate_millihz', 'reverb_preset', 'scene_id', 'configuration_revision', 'scene_status', 'key_hold']
    .forEach(function (k) { FPGA_PARAMS[PARAM_ID[k]] = true; });
  var ESP_PARAMS = {};
  ['ble_name', 'wifi_ssid', 'record_rate_hz', 'record_bits', 'record_channels']
    .forEach(function (k) { ESP_PARAMS[PARAM_ID[k]] = true; });

  /** Param kinds, because 07/08 are ESP provisioning *strings*, not uint32. */
  var ParamKind = { U32: 'u32', S32: 's32', STRING: 'string', READONLY: 'readonly' };

  function u32max(min, max, def) {
    return { kind: ParamKind.U32, min: min, max: max, def: def };
  }
  //: Every row of U1 §5, with owner, range, default and whether PARAM_SET is
  //: even the right transport. `pending` means published but not wired on the
  //: device yet: the App must never render those as applied.
  var PARAM_INFO = {};
  (function () {
    function add(id, owner, spec, note, pending) {
      PARAM_INFO[id] = {
        id: id, name: PARAM_ALIAS[id] || PARAM_NAME[id], port_name: PARAM_NAME[id],
        owner: owner, kind: spec.kind, min: spec.min, max: spec.max, def: spec.def,
        signed: spec.kind === ParamKind.S32,
        text: spec.text || null, note: note || '', pending: !!pending
      };
    }
    var FPGA = 'FPGA', ESP = 'ESP32', FPGA_B = 'FPGA→B', FPGA_A = 'FPGA→A';
    add(0x01, FPGA, u32max(1, 3, 3),
      '仅全键松开时更改，否则 BUSY', true);
    add(0x02, FPGA, { kind: ParamKind.READONLY, min: 0, max: 255, def: 0 },
      'keymap_rev 只读，由键位表版本决定', true);
    add(0x03, FPGA, u32max(0, 16384, 2048),
      '压力 floor Q15（U1 名 pressure_floor_q15）', true);
    add(0x04, FPGA, u32max(0, 512, 32),
      '压力死区码（U1 名 pressure_deadzone）', true);
    add(0x05, FPGA, u32max(0, 6, 0),
      '未实现音色回 UNSUPPORTED，只影响新的 note-on', true);
    add(0x06, FPGA, u32max(0, 32768, 32768),
      'FPGA 整机主音量，不是 App 本地试听音量', true);
    add(0x07, ESP, { kind: ParamKind.STRING, min: null, max: null, def: null,
                     text: 'ESP 本地配网的设备名，不是 uint32' },
      'ESP local provisioning: device name', false);
    add(0x08, ESP, { kind: ParamKind.STRING, min: null, max: null, def: null,
                     text: 'ESP 本地配网的 SSID，不是 uint32' },
      'ESP local provisioning: Wi-Fi SSID', false);
    add(0x09, ESP, { kind: ParamKind.READONLY, min: 16000, max: 16000, def: 16000 },
      '录音采样率只读；不能改 FPGA 采样率', false);
    add(0x0A, ESP, { kind: ParamKind.READONLY, min: 16, max: 16, def: 16 },
      '录音位深只读 16 bit', false);
    add(0x0B, ESP, { kind: ParamKind.READONLY, min: 1, max: 1, def: 1 },
      '录音声道数只读：单声道', false);
    add(0x0C, FPGA, u32max(128, 512, 256),
      '曲谱 tempo_scale Q8；有效 BPM 仍需 20～300', true);
    add(0x0D, FPGA_B, u32max(0, 255, 32), 'LED 亮度', true);
    add(0x10, FPGA_A, { kind: ParamKind.S32, min: -51200, max: 51200, def: 0 },
      'bend_cents_q8：signed32 传输、sign-extend 18', true);
    // 0x11 and 0x20..0x26: defaults are the frozen table's values
    // (vectors_candidate.json `param_table` / the reference PARAM_TABLE), not
    // invented here. They are shown in the UI's 默认 column while the ids stay
    // PENDING until the FPGA actually implements them.
    add(0x11, FPGA_A, u32max(0, 12800, 0), 'vibrato_depth_cents_q8', true);
    add(0x12, FPGA_A, u32max(0, 10000, 5000), 'vibrato_rate_millihz', true);
    add(0x20, FPGA_B, u32max(0, 3, 0), 'fx_mode', true);
    add(0x21, FPGA_B, u32max(0, 32768, 0), 'wet_q15', true);
    add(0x22, FPGA_B, u32max(0, 31129, 16384), 'feedback_q15', true);
    add(0x23, FPGA_B, u32max(1, 8192, 2400), 'delay_samples', true);
    add(0x24, FPGA_B, u32max(0, 8192, 0), 'chorus_depth_q8', true);
    add(0x25, FPGA_B, u32max(0, 5000, 0), 'chorus_rate_millihz', true);
    add(0x26, FPGA_B, u32max(0, 3, 0), 'reverb_preset', true);
    add(0x27, FPGA, u32max(0, 4, 255), '场景0..4；回读255表示自定义', true);
    add(0x28, FPGA, {kind:ParamKind.READONLY,min:0,max:65535,def:0}, '场景配置版本', true);
    add(0x29, FPGA, {kind:ParamKind.READONLY,min:0,max:131071,def:255}, '场景应用状态', true);
    add(0x2A, FPGA, u32max(0,1,0), '按键保持；挑战时自动关闭，开启返回 BUSY', true);
  })();

  /** Ids the App may PUT on the wire as uint32 PARAM_SET. */
  function paramWritable(id) {
    var i = PARAM_INFO[id];
    if (!i) return false;
    return i.kind === ParamKind.U32 || i.kind === ParamKind.S32;
  }
  /** Ids that must go through the ESP local-provisioning path, never PARAM_SET. */
  function paramIsProvisioning(id) {
    var i = PARAM_INFO[id];
    return !!i && i.kind === ParamKind.STRING;
  }
  /** Display name: the U1 published name when it differs from the port's key. */
  function paramLabel(id) {
    var i = PARAM_INFO[id];
    return i ? i.name : ('0x' + Number(id).toString(16));
  }
  /** "0..512" / "-51200..51200" / "只读 16000" style range text. */
  function paramRangeText(id) {
    var i = PARAM_INFO[id];
    if (!i) return '—';
    if (i.kind === ParamKind.STRING) return i.text || 'ESP 本地配网字符串';
    if (i.kind === ParamKind.READONLY) return '只读 ' + i.min + (i.min===i.max ? '' : '..'+i.max);
    return i.min + '..' + i.max;
  }

  // ------------------------------------------------------------------- CRC-16

  var CRC_TABLE = (function () {
    var table = new Uint16Array(256);
    for (var i = 0; i < 256; i++) {
      var crc = i << 8;
      for (var b = 0; b < 8; b++) {
        crc = (crc & 0x8000) ? ((crc << 1) ^ 0x1021) & 0xFFFF : (crc << 1) & 0xFFFF;
      }
      table[i] = crc;
    }
    return table;
  })();

  function crc16(data, start, end, crc) {
    crc = (crc === undefined) ? 0xFFFF : crc;
    start = start || 0;
    end = (end === undefined) ? data.length : end;
    for (var i = start; i < end; i++) {
      crc = ((crc << 8) & 0xFFFF) ^ CRC_TABLE[((crc >> 8) ^ data[i]) & 0xFF];
    }
    return crc;
  }

  /** CRC over the ASCII string "123456789" — the standard check vector. */
  function crc16Check() {
    var s = '123456789', a = [];
    for (var i = 0; i < s.length; i++) a.push(s.charCodeAt(i));
    return crc16(a);
  }

  // ------------------------------------------------- CRC-32/IEEE (U1 §4)
  //
  // SCORE_BEGIN and SCORE_END carry a CRC-32/IEEE of the whole FSC1 container.
  // Reflected poly 0xEDB88320, init 0xFFFFFFFF, final xor 0xFFFFFFFF. The
  // resumable seed is the *previous zlib-style result* (seed 0 for a fresh
  // run), exactly like `zlib.crc32(data, crc)`: seeding with 0xFFFFFFFF instead
  // would prepend four 0xFF bytes and give 0xD202D277 for "123456789" rather
  // than the required 0xCBF43926.

  var CRC32_TABLE = (function () {
    var table = new Uint32Array(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var b = 0; b < 8; b++) {
        c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[i] = c >>> 0;
    }
    return table;
  })();

  /** CRC-32/IEEE, byte-at-a-time. `seed` resumes a previous call (zlib order). */
  function crc32Ieee(data, seed) {
    if (data === undefined || data === null) throw new Error('crc32Ieee: no data');
    var crc = ((seed === undefined || seed === null) ? 0 : seed) ^ 0xFFFFFFFF;
    crc = crc >>> 0;
    for (var i = 0; i < data.length; i++) {
      crc = (crc >>> 8) ^ CRC32_TABLE[(crc ^ data[i]) & 0xFF];
    }
    return (crc ^ 0xFFFFFFFF) >>> 0;
  }

  /** CRC-32 over the ASCII string "123456789" — the standard check vector. */
  function crc32Check() {
    var s = '123456789', a = [];
    for (var i = 0; i < s.length; i++) a.push(s.charCodeAt(i));
    return crc32Ieee(a);
  }

  // ---------------------------------------------------------------- encoding

  function bytes(n) { return new Uint8Array(n); }

  function encodeFrame(typeId, seq, payload, ackRequested) {
    payload = payload || bytes(0);
    if (payload.length > MAX_PAYLOAD) {
      throw new Error('payload too large: ' + payload.length + ' > ' + MAX_PAYLOAD);
    }
    if (ackRequested === undefined || ackRequested === null) {
      ackRequested = !!ACK_REQUIRED[typeId & 0x7F];
    }
    if((typeId & 0x7F)===T.CHALLENGE_RSP)ackRequested=false;
    var wire = (typeId & 0x7F) | (ackRequested ? ACK_FLAG : 0);
    var total = HEADER_LEN + payload.length + CRC_LEN;
    var out = bytes(total);
    out[0] = SOF[0]; out[1] = SOF[1];
    out[2] = VER; out[3] = wire;
    out[4] = seq & 0xFF; out[5] = (seq >> 8) & 0xFF;
    out[6] = payload.length & 0xFF; out[7] = (payload.length >> 8) & 0xFF;
    out.set(payload, HEADER_LEN);
    // CRC covers ver..payload, i.e. everything after the 2-byte SOF.
    var crc = crc16(out, 2, HEADER_LEN + payload.length);
    out[HEADER_LEN + payload.length] = crc & 0xFF;
    out[HEADER_LEN + payload.length + 1] = (crc >> 8) & 0xFF;
    return out;
  }

  // ----------------------------------------------------------------- parsing

  function FrameParser() {
    this.buf = [];
    this.stats = { frames_ok: 0, crc_error: 0, bad_header: 0, resync_bytes: 0, bytes_in: 0 };
  }

  FrameParser.prototype.feed = function (data) {
    var out = [];
    if (!data || !data.length) return out;
    this.stats.bytes_in += data.length;
    for (var i = 0; i < data.length; i++) this.buf.push(data[i] & 0xFF);
    var self = this;
    function findSof() {
      for (var j = 0; j + 1 < self.buf.length; j++) {
        if (self.buf[j] === SOF[0] && self.buf[j + 1] === SOF[1]) return j;
      }
      return -1;
    }
    for (;;) {
      var pos = findSof();
      if (pos < 0) {
        // Keep a trailing 0xA5: it may be the first half of a split SOF.
        var keep = (self.buf.length && self.buf[self.buf.length - 1] === SOF[0]) ? 1 : 0;
        self.stats.resync_bytes += self.buf.length - keep;
        self.buf = keep ? [self.buf[self.buf.length - 1]] : [];
        break;
      }
      if (pos > 0) {
        self.stats.resync_bytes += pos;
        self.buf.splice(0, pos);
      }
      if (self.buf.length < HEADER_LEN) break;
      var ver = self.buf[2];
      var wireType = self.buf[3];
      var seq = self.buf[4] | (self.buf[5] << 8);
      var plen = self.buf[6] | (self.buf[7] << 8);
      if (ver !== VER || plen > MAX_PAYLOAD) {
        self.stats.bad_header++;
        self.buf.splice(0, 2);
        continue;
      }
      var total = HEADER_LEN + plen + CRC_LEN;
      if (self.buf.length < total) break;
      var slice = Uint8Array.from(self.buf.slice(2, HEADER_LEN + plen));
      var crcRx = self.buf[HEADER_LEN + plen] | (self.buf[HEADER_LEN + plen + 1] << 8);
      if (crcRx !== crc16(slice)) {
        self.stats.crc_error++;
        self.buf.splice(0, 2);
        continue;
      }
      out.push({
        type_id: wireType & 0x7F,
        type_name: TYPE_NAMES[wireType & 0x7F] || ('0x' + (wireType & 0x7F).toString(16)),
        seq: seq,
        ack_requested: !!(wireType & ACK_FLAG),
        payload: Uint8Array.from(self.buf.slice(HEADER_LEN, HEADER_LEN + plen)),
        ver: ver
      });
      self.stats.frames_ok++;
      self.buf.splice(0, total);
    }
    return out;
  };

  /** Mirrors SeqTracker: duplicate/stale detection plus gap accounting. */
  function SeqTracker(window) {
    this.last = null;
    this.window = window || 32768;
    this.duplicates = 0; this.stale = 0; this.gaps = 0; this.dropped = 0;
  }
  SeqTracker.prototype.check = function (seq) {
    seq = ((seq % 0x10000) + 0x10000) % 0x10000;
    if (this.last === null) { this.last = seq; return 'new'; }
    var diff = ((seq - this.last) % 0x10000 + 0x10000) % 0x10000;
    if (diff === 0) { this.duplicates++; return 'duplicate'; }
    if (diff === 1) { this.last = seq; return 'new'; }
    if (diff > this.window) { this.stale++; return 'stale'; }
    this.gaps++; this.dropped += diff - 1; this.last = seq;
    return 'gap';
  };

  // ------------------------------------------------------------ payload pack

  function u8(a) { return Uint8Array.from(a); }

  /** UTF-8 encode a JS string. U1 §4 measures the FSC1 name in UTF-8 bytes. */
  function utf8Bytes(str) {
    if (typeof TextEncoder !== 'undefined') return new TextEncoder().encode(String(str));
    // Minimal fallback for engines without TextEncoder (older in-app browsers).
    var out = [];
    var s = String(str);
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xC0 | (c >> 6), 0x80 | (c & 0x3F));
      else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
        var c2 = s.charCodeAt(i + 1);
        if (c2 >= 0xDC00 && c2 <= 0xDFFF) {
          var cp = 0x10000 + ((c - 0xD800) << 10) + (c2 - 0xDC00);
          out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F),
                   0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F));
          i++;
        } else out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F));
      } else out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F));
    }
    return Uint8Array.from(out);
  }
  function utf8ByteLength(str) { return utf8Bytes(str).length; }

  /** STATUS TLV records: id uint8, len uint8, value little-endian. */
  function parseTlv(payload) {
    var out = [];
    var i = 0;
    while (i + 2 <= payload.length) {
      var id = payload[i], len = payload[i + 1];
      if (len > 4 || i + 2 + len > payload.length) {
        // Truncated or oversized record: stop rather than read past the frame.
        out.push({ id: id, length: len, valid: false, value: null });
        break;
      }
      var v = 0;
      for (var k = 0; k < len; k++) v |= payload[i + 2 + k] << (8 * k);
      out.push({ id: id, length: len, valid: true, value: v >>> 0 });
      i += 2 + len;
    }
    return out;
  }

  /** U1 §4 capacity TLVs. Unknown tags are skipped, never guessed. */
  function parseStatusTlvs(payload) {
    var records = parseTlv(payload);
    var o = {
      records: records, tags: {}, unknown_tags: [], truncated: false,
      max_score_bytes: null, max_score_events: null,
      max_delay_samples: null, supported_timbres: null
    };
    for (var i = 0; i < records.length; i++) {
      var r = records[i];
      if (!r.valid) { o.truncated = true; continue; }
      o.tags[r.id] = r.value;
      switch (r.id) {
        case TLV.MAX_SCORE_BYTES: o.max_score_bytes = r.value; break;
        case TLV.MAX_SCORE_EVENTS: o.max_score_events = r.value & 0xFFFF; break;
        case TLV.MAX_DELAY_SAMPLES: o.max_delay_samples = r.value & 0xFFFF; break;
        case TLV.SUPPORTED_TIMBRES: o.supported_timbres = r.value & 0xFFFF; break;
        default:
          // Skip, do not guess. Only a tag this build does not know at all is
          // worth reporting as unknown; a known tag with no UI meaning yet is
          // still available through o.tags.
          if (!TLV_KNOWN[r.id]) o.unknown_tags.push(r.id);
          break;
      }
    }
    return o;
  }

  /** Signed32 transport for 0x10 (bend_cents_q8): sign-extended on the wire. */
  function toSigned32(v) {
    var u = v >>> 0;
    return u >= 0x80000000 ? u - 0x100000000 : u;
  }

  function packKeymap(notes, revision) {
    if (notes.length !== 8) throw new Error('keymap needs exactly 8 notes');
    var out = bytes(9);
    for (var i = 0; i < 8; i++) {
      var n = notes[i];
      if (!(n >= 0 && n <= 127)) throw new Error('MIDI note out of range: ' + n);
      out[i] = n;
    }
    out[8] = (revision || 0) & 0xFF;
    return out;
  }
  function parseKeymap(p) {
    if (p.length !== 9) throw new Error('keymap payload must be 9 bytes, got ' + p.length);
    var notes = [];
    for (var i = 0; i < 8; i++) notes.push(p[i]);
    return { notes: notes, revision: p[8] };
  }
  // PARAM_SET: uint8 id + uint32 value = 5 bytes (same id width as
  // PARAM_GET / PARAM_RSP / PARAM_RESULT).
  function packParamSet(id, value) {
    var v = value >>> 0;
    return u8([id & 0xFF, v & 0xFF, (v >>> 8) & 0xFF, (v >>> 16) & 0xFF, (v >>> 24) & 0xFF]);
  }
  function parseParamSet(p) {
    if (p.length !== 5) throw new Error('PARAM_SET payload must be 5 bytes, got ' + p.length);
    return { id: p[0], value: (p[1] | (p[2] << 8) | (p[3] << 16) | (p[4] * 16777216)) >>> 0 };
  }
  /** PARAM_GET: uint8 id = 1 byte. */
  function packParamGet(id) { return u8([id & 0xFF]); }
  function parseParamResult(p) {
    if (p.length < 4) throw new Error('short PARAM_RESULT');
    return { id: p[0], state: p[1], detail: p[2] | (p[3] << 8) };
  }
  function parseParamRsp(p) {
    if (p.length < 6) throw new Error('short PARAM_RSP');
    return {
      id: p[0], state: p[1],
      value: (p[2] | (p[3] << 8) | (p[4] << 16) | (p[5] * 16777216)) >>> 0
    };
  }
  function parseAck(p) {
    if (p.length < 3) throw new Error('short ACK payload');
    return { acked_seq: p[0] | (p[1] << 8), status: p[2] };
  }
  function encodeAck(seq, ackedSeq, status) {
    return encodeFrame(T.ACK, seq,
      u8([ackedSeq & 0xFF, (ackedSeq >> 8) & 0xFF, (status || 0) & 0xFF]), false);
  }
  function packParamRsp(id, state, value) {
    var v = value >>> 0;
    return u8([id & 0xFF, state & 0xFF, v & 0xFF, (v >>> 8) & 0xFF,
               (v >>> 16) & 0xFF, (v >>> 24) & 0xFF]);
  }
  function packParamResult(id, state, detail) {
    detail = detail || 0;
    return u8([id & 0xFF, state & 0xFF, detail & 0xFF, (detail >> 8) & 0xFF]);
  }
  function parseAudioData(p) {
    if (p.length < 8 || (p.length - 8) % 2) throw new Error('bad AUDIO_DATA length: ' + p.length);
    var seq32 = (p[0] | (p[1] << 8) | (p[2] << 16) | (p[3] * 16777216)) >>> 0;
    var first = (p[4] | (p[5] << 8) | (p[6] << 16) | (p[7] * 16777216)) >>> 0;
    var n = (p.length - 8) / 2;
    var samples = new Int16Array(n);
    for (var i = 0; i < n; i++) {
      var v = p[8 + 2 * i] | (p[9 + 2 * i] << 8);
      samples[i] = (v & 0x8000) ? v - 0x10000 : v;
    }
    return { seq32: seq32, first_sample_index: first, samples: samples };
  }
  function parseAudioGap(p) {
    if (p.length < 8) throw new Error('short AUDIO_GAP');
    return {
      first_missing: (p[0] | (p[1] << 8) | (p[2] << 16) | (p[3] * 16777216)) >>> 0,
      count: (p[4] | (p[5] << 8) | (p[6] << 16) | (p[7] * 16777216)) >>> 0
    };
  }
  function parseStatsRsp(p) {
    if (p.length < 20) throw new Error('short STATS_RSP');
    function u32(o) { return (p[o] | (p[o + 1] << 8) | (p[o + 2] << 16) | (p[o + 3] * 16777216)) >>> 0; }
    return {
      rx_bytes: u32(0), rx_frames: u32(4), crc_errors: u32(8),
      dropped_frames: u32(12), flow_stalls: u32(16)
    };
  }
  function packLoopbackCtrl(mode, target, fps) {
    return u8([mode & 0xFF, target & 0xFF, (target >> 8) & 0xFF, fps & 0xFF, (fps >> 8) & 0xFF]);
  }
  function packLoopbackData(seq32, stamp, fill) {
    var n = fill === undefined ? 500 : fill;
    var out = bytes(8 + n);
    out[0] = seq32 & 0xFF; out[1] = (seq32 >>> 8) & 0xFF;
    out[2] = (seq32 >>> 16) & 0xFF; out[3] = (seq32 >>> 24) & 0xFF;
    out[4] = stamp & 0xFF; out[5] = (stamp >>> 8) & 0xFF;
    out[6] = (stamp >>> 16) & 0xFF; out[7] = (stamp >>> 24) & 0xFF;
    for (var i = 0; i < n; i++) out[8 + i] = (i * 31 + 7) & 0xFF;
    return out;
  }
  function packRecCtrl(cmd) { return u8([cmd & 0xFF]); }
  function packScoreCtrl(cmd, arg) {
    arg = arg || 0;
    return u8([cmd & 0xFF, arg & 0xFF, (arg >>> 8) & 0xFF, (arg >>> 16) & 0xFF, (arg >>> 24) & 0xFF]);
  }

  // ------------------------------------------------------------------- score

  /**
   * Build the FSC1 container that the App uploads and the firmware parses.
   *
   * Frozen layout (docs/handoff/communication/接口候选.md §4.4):
   *   14 B header "<4sBBHHHBB": "FSC1", version 1, flags 0, tempo_bpm u16,
   *   ticks_per_beat u16, event count u16, name byte length u8, reserved 0,
   *   then the UTF-8 name, then 6 B per event "<HBBH".
   *
   * `notes` may be objects {deltaTicks, note, velocity, durationTicks} or the
   * equivalent [delta, note, velocity, duration] tuples (the frozen vectors use
   * tuples, so both shapes must produce identical bytes).
   */
  function buildScoreContainer(spec) {
    spec = spec || {};
    var name = spec.name === undefined || spec.name === null ? '' : String(spec.name);
    var tempoBpm = spec.tempoBpm;
    var ticksPerBeat = (spec.ticksPerBeat === undefined || spec.ticksPerBeat === null)
      ? TICKS_PER_BEAT_DEFAULT : spec.ticksPerBeat;
    var notes = spec.notes || [];
    var maxBytes = (spec.maxBytes === undefined || spec.maxBytes === null)
      ? Infinity : spec.maxBytes;
    var maxEvents = (spec.maxEvents === undefined || spec.maxEvents === null)
      ? BOARD_MAX_SCORE_EVENTS : spec.maxEvents;
    // U1 §4 first-version ceiling always applies, even when the device has not
    // reported its own capacity (never assume the 4096-event format limit).
    if (maxEvents > BOARD_MAX_SCORE_EVENTS) maxEvents = BOARD_MAX_SCORE_EVENTS;
    if (maxBytes > BOARD_MAX_SCORE_BYTES) maxBytes = BOARD_MAX_SCORE_BYTES;
    if (spec.maxBytes !== undefined && spec.maxBytes !== null && !(spec.maxBytes > 0)) {
      throw new Error('device reports no score capacity (max_score_bytes=' + spec.maxBytes + ')');
    }
    var raw = utf8Bytes(name);
    if (raw.length > SCORE_NAME_MAX) {
      throw new Error('曲谱名超出 47 字节 UTF-8（当前 ' + raw.length + ' 字节）');
    }
    if (!(tempoBpm >= SCORE_BPM_MIN && tempoBpm <= SCORE_BPM_MAX)) {
      throw new Error('BPM 超出 20～300（当前 ' + tempoBpm + '）');
    }
    if (!(ticksPerBeat >= SCORE_PPQ_MIN && ticksPerBeat <= SCORE_PPQ_MAX)) {
      throw new Error('PPQ 超出 24～960（当前 ' + ticksPerBeat + '）');
    }
    if (notes.length > maxEvents) {
      throw new Error('事件数超出设备容量：' + notes.length + ' > ' + maxEvents);
    }
    if (notes.length > 0xFFFF) throw new Error('事件数超出 FSC1 格式上限 65535');
    var head = [];
    'FSC1'.split('').forEach(function (c) { head.push(c.charCodeAt(0)); });
    head.push(SCORE_VERSION, 0);
    head.push(tempoBpm & 0xFF, (tempoBpm >> 8) & 0xFF);
    head.push(ticksPerBeat & 0xFF, (ticksPerBeat >> 8) & 0xFF);
    head.push(notes.length & 0xFF, (notes.length >> 8) & 0xFF);
    head.push(raw.length, 0);
    var body = [];
    for (var i = 0; i < raw.length; i++) body.push(raw[i]);
    notes.forEach(function (ev) {
      var delta, note, vel, dur;
      if (ev && typeof ev === 'object' && !(ev instanceof Array)) {
        delta = ev.deltaTicks; note = ev.note;
        vel = (ev.velocity === undefined) ? 100 : ev.velocity;
        dur = ev.durationTicks;
      } else {
        delta = ev[0]; note = ev[1]; vel = ev[2]; dur = ev[3];
      }
      if (!(note >= 0 && note <= 127) || !(vel >= 0 && vel <= 127)) {
        throw new Error('note/velocity out of range');
      }
      if (!(delta >= 0 && delta <= 0xFFFF) || !(dur >= 0 && dur <= 0xFFFF)) {
        throw new Error('delta/duration out of range');
      }
      body.push(delta & 0xFF, (delta >> 8) & 0xFF, note, vel, dur & 0xFF, (dur >> 8) & 0xFF);
    });
    var out = u8(head.concat(body));
    if (out.length > maxBytes) {
      throw new Error('文件超出设备容量：' + out.length + ' 字节 > ' + maxBytes);
    }
    return out;
  }

  /**
   * Frozen tuple-form wrapper around buildScoreContainer. `opts.maxBytes` /
   * `opts.maxEvents` are the *device's* advertised capacity (STATUS TLV 8/9).
   */
  function packScore(name, tempoBpm, notes, ticksPerBeat, opts) {
    opts = opts || {};
    if (opts.maxBytes !== null && opts.maxBytes !== undefined && !(opts.maxBytes > 0)) {
      throw new Error('device reports no score capacity (max_score_bytes=' + opts.maxBytes + ')');
    }
    return buildScoreContainer({
      name: name, tempoBpm: tempoBpm, notes: notes,
      ticksPerBeat: (ticksPerBeat === undefined || ticksPerBeat === null)
        ? TICKS_PER_BEAT_DEFAULT : ticksPerBeat,
      maxBytes: opts.maxBytes, maxEvents: opts.maxEvents
    });
  }

  // ---- SCORE_* upload payloads (接口候选.md §4.4) ----

  /** SCORE_BEGIN: total_len u32, crc32 u32, tempo_bpm u16, note_count u8, flags u8. */
  function packScoreBegin(totalLen, crc32, tempoBpm, noteCount, flags) {
    var f = flags || 0;
    var n = noteCount > 255 ? 0xFF : noteCount;
    return u8([
      totalLen & 0xFF, (totalLen >>> 8) & 0xFF, (totalLen >>> 16) & 0xFF, (totalLen >>> 24) & 0xFF,
      crc32 & 0xFF, (crc32 >>> 8) & 0xFF, (crc32 >>> 16) & 0xFF, (crc32 >>> 24) & 0xFF,
      tempoBpm & 0xFF, (tempoBpm >>> 8) & 0xFF,
      n & 0xFF, f & 0xFF
    ]);
  }

  /** SCORE_CHUNK: offset u32 (must equal the next expected offset) + data. */
  function packScoreChunk(offset, data) {
    var d = data || bytes(0);
    if (4 + d.length > MAX_PAYLOAD) {
      throw new Error('SCORE_CHUNK payload too large: ' + (4 + d.length) + ' > ' + MAX_PAYLOAD);
    }
    var out = u8(new Array(4 + d.length));
    out[0] = offset & 0xFF; out[1] = (offset >>> 8) & 0xFF;
    out[2] = (offset >>> 16) & 0xFF; out[3] = (offset >>> 24) & 0xFF;
    out.set(d, 4);
    return out;
  }

  /** SCORE_END: crc32 u32 + total_len u32. */
  function packScoreEnd(crc32, totalLen) {
    return u8([
      crc32 & 0xFF, (crc32 >>> 8) & 0xFF, (crc32 >>> 16) & 0xFF, (crc32 >>> 24) & 0xFF,
      totalLen & 0xFF, (totalLen >>> 8) & 0xFF, (totalLen >>> 16) & 0xFF, (totalLen >>> 24) & 0xFF
    ]);
  }

  /** Largest SCORE_CHUNK data slice: MAX_PAYLOAD minus the u32 offset. */
  var SCORE_CHUNK_DATA_MAX = MAX_PAYLOAD - 4;


  function parseScore(data) {
    if (data.length < 14) throw new Error('score too short');
    var magic = String.fromCharCode(data[0], data[1], data[2], data[3]);
    if (magic !== SCORE_MAGIC) throw new Error('bad score magic');
    var ver = data[4];
    if (ver !== 1) throw new Error('unsupported score version ' + ver);
    var tempo = data[6] | (data[7] << 8);
    var tpb = data[8] | (data[9] << 8);
    var count = data[10] | (data[11] << 8);
    var nameLen = data[12];
    if (nameLen > SCORE_NAME_MAX) throw new Error('score name too long');
    var pos = 14 + nameLen;
    if (data.length !== pos + count * 6) throw new Error('score length mismatch');
    // The name is UTF-8 on the wire (FSC1). Decoding it byte-by-byte as
    // Latin-1 turned every Chinese sample name into mojibake, so decode the
    // slice properly and fall back only for engines without TextDecoder.
    var name;
    var nameBytes = data.slice ? data.slice(14, 14 + nameLen) : data.subarray(14, 14 + nameLen);
    if (typeof TextDecoder !== 'undefined') {
      name = new TextDecoder('utf-8').decode(
        nameBytes instanceof Uint8Array ? nameBytes : new Uint8Array(nameBytes));
    } else {
      name = '';
      for (var b = 0; b < nameBytes.length; b++) name += String.fromCharCode(nameBytes[b]);
    }
    var notes = [];
    for (var k = 0; k < count; k++) {
      notes.push([
        data[pos] | (data[pos + 1] << 8), data[pos + 2], data[pos + 3],
        data[pos + 4] | (data[pos + 5] << 8)
      ]);
      pos += 6;
    }
    return {
      version: ver, flags: data[5], tempo_bpm: tempo, ticks_per_beat: tpb,
      name: name, notes: notes
    };
  }

  // --------------------------------------------------------------------- WAV

  function wavHeader(dataBytes, rate, bits, channels) {
    rate = rate || 16000; bits = bits || 16; channels = channels || 1;
    var byteRate = rate * channels * bits / 8;
    var align = channels * bits / 8;
    var out = new Uint8Array(WAV_HEADER_LEN + 0);
    var s = 'RIFF';
    for (var i = 0; i < 4; i++) out[i] = s.charCodeAt(i);
    var dv = new DataView(out.buffer);
    dv.setUint32(4, 36 + dataBytes, true);
    s = 'WAVEfmt ';
    for (i = 0; i < 8; i++) out[8 + i] = s.charCodeAt(i);
    dv.setUint32(16, 16, true);
    dv.setUint16(20, 1, true);
    dv.setUint16(22, channels, true);
    dv.setUint32(24, rate, true);
    dv.setUint32(28, byteRate, true);
    dv.setUint16(32, align, true);
    dv.setUint16(34, bits, true);
    s = 'data';
    for (i = 0; i < 4; i++) out[36 + i] = s.charCodeAt(i);
    dv.setUint32(40, dataBytes, true);
    return out;
  }

  function buildWav(pcm, rate, bits, channels) {
    var head = wavHeader(pcm.length, rate, bits, channels);
    var out = new Uint8Array(head.length + pcm.length);
    out.set(head, 0);
    out.set(pcm, head.length);
    return out;
  }

  function parseWav(data) {
    if (data.length < WAV_HEADER_LEN) throw new Error('not a RIFF/WAVE file');
    if (String.fromCharCode(data[0], data[1], data[2], data[3]) !== 'RIFF' ||
        String.fromCharCode(data[8], data[9], data[10], data[11]) !== 'WAVE') {
      throw new Error('not a RIFF/WAVE file');
    }
    var dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
    var fmt = dv.getUint16(20, true);
    if (fmt !== 1) throw new Error('not PCM');
    var channels = dv.getUint16(22, true);
    var rate = dv.getUint32(24, true);
    var bits = dv.getUint16(34, true);
    var fmtSize = dv.getUint32(16, true);
    var pos = 20 + fmtSize;
    while (pos + 8 <= data.length) {
      var cid = String.fromCharCode(data[pos], data[pos + 1], data[pos + 2], data[pos + 3]);
      var csize = dv.getUint32(pos + 4, true);
      if (cid === 'data') {
        var actual = data.length - (pos + 8);
        return {
          rate: rate, bits: bits, channels: channels, declared_bytes: csize,
          actual_bytes: actual, consistent: csize === actual
        };
      }
      pos += 8 + csize + (csize & 1);
    }
    throw new Error('no data chunk');
  }

  // ------------------------------------------------------------------- misc

  var NOTE_NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
  function noteName(n) {
    if (n < 0 || n > 127) return String(n);
    return NOTE_NAMES[n % 12] + (Math.floor(n / 12) - 1);
  }

  /** Assemble a WAV from received AUDIO_DATA frames, keeping the holes honest.
   *
   *  U1 §4: the length of the exported WAV comes from the set of *unique*
   *  sample indices actually received, so a duplicated/replayed audio frame
   *  can never inflate the file. Missing samples are reported, never smoothed
   *  over: a hole is padded with zeros and counted as a gap event.
   */
  function AudioAssembler(opts) {
    opts = opts || {};
    this.rate = opts.rate || AUDIO_RATE_HZ;
    this.chunks = [];               // canonical samples, no duplicates
    this.onChunk = opts.onChunk || null;
    this.retainSamples = opts.retainSamples === undefined ? Infinity : opts.retainSamples;
    this.retainedSamples = 0;
    // Accepted samples and explicit silence always form one sealed interval.
    // A per-sample string-key map would grow to 28.8M properties in 30 minutes.
    this.seen_size = 0;
    this.first_index = null;
    this.frames = 0;                // new (non-duplicate) frames taken
    this.duplicate_frames = 0;      // replay of an index range already held
    this.replayed_samples = 0;      // samples dropped as duplicates
    this.rejected_frames = 0;       // 4 GiB index space exhausted
    this.gap_events = 0;
    this.inserted_silence = 0;
    this.reported_gap_samples = 0;
    this.out_of_order = 0;
    this.last_seq32 = null;
    this.flushed = false;
    this._pending_reports = [];
  }
  AudioAssembler.prototype._has = function (idx) {
    return this.first_index!==null && idx>=this.first_index && idx<this.first_index+this.seen_size;
  };
  AudioAssembler.prototype._append = function (samples) {
    if(this.onChunk)this.onChunk(samples);
    this.chunks.push(samples);this.retainedSamples+=samples.length;
    while(this.chunks.length&&this.retainedSamples-this.chunks[0].length>=this.retainSamples)this.retainedSamples-=this.chunks.shift().length;
    if(this.retainedSamples>this.retainSamples){var skip=this.retainedSamples-this.retainSamples;this.chunks[0]=this.chunks[0].slice(skip);this.retainedSamples-=skip;}
  };
  AudioAssembler.prototype.push = function (frame) {
    var d = parseAudioData(frame.payload);
    if (this.last_seq32 !== null && d.seq32 !== ((this.last_seq32 + 1) >>> 0)) {
      this.out_of_order++;
    }
    this.last_seq32 = d.seq32;
    var first = d.first_sample_index >>> 0;
    if (this.first_index === null) this.first_index = first;
    // Anything before the first accepted sample would be negative audio time;
    // it cannot appear in the WAV, so it is reported rather than kept.
    if (first < this.first_index) {
      this.rejected_frames++;
      this.replayed_samples += d.samples.length;
      return;
    }
    var lo = first, hi = first + d.samples.length;   // [lo, hi)
    if (hi > 0xFFFFFFFF) { this.rejected_frames++; return; }
    // Whole frame already held: a replay must not inflate length or frame count.
    if (this._has(lo) && this._has(hi - 1)) {
      this.duplicate_frames++;
      this.replayed_samples += d.samples.length;
      return;
    }
    var expected = this.first_index + this.seen_size;
    if (lo > expected) {
      // Never silently bridge a hole: pad with silence and count it once, even
      // when the device already sent an AUDIO_GAP for the same span.
      var missing = lo - expected;
      var already = false;
      for (var i = 0; i < this._pending_reports.length; i++) {
        var r = this._pending_reports[i];
        if (r.start === expected && r.count === missing) {
          this._pending_reports.splice(i, 1);
          already = true;
          break;
        }
      }
      if (!already) this.gap_events++;
      if(this.onChunk){for(var z=0;z<missing;z+=4096)this._append(new Int16Array(Math.min(4096,missing-z)));}
      else this._append(new Int16Array(missing));
      this.seen_size += missing;
      this.inserted_silence += missing;
      expected = lo;
    }
    if (expected >= hi) {
      // Entirely inside indices already received: keep nothing but be honest.
      this.replayed_samples += d.samples.length;
      return;
    }
    if (lo < expected) {
      // Partial overlap: the new part starts at `expected` inside this frame.
      var skip = expected - lo;
      this.replayed_samples += skip;
      this._append(d.samples.slice(skip));
      this.seen_size += hi - expected;
    } else {
      this._append(d.samples);
      this.seen_size += hi - lo;
    }
    this.frames++;
  };
  /** AUDIO_GAP from the device: an explicit report of lost samples. */
  AudioAssembler.prototype.noteGap = function (gap) {
    this.gap_events++;
    this.reported_gap_samples += gap.count;
    this._pending_reports.push({ start: gap.first_missing, count: gap.count });
    return gap;
  };
  /** U1 §4: STOP flushes the tail (the final packet may be shorter than 250). */
  AudioAssembler.prototype.flush = function () {
    var late = 0;
    for (var i = 0; i < this._pending_reports.length; i++) {
      late += this._pending_reports[i].count;
    }
    this._pending_reports = [];
    this.flushed = true;
    return { tail_samples: this.seen_size, unbacked_gap_samples: late };
  };
  AudioAssembler.prototype.pcmLength = function () {
    if (this.first_index === null) return 0;
    return this.seen_size;
  };
  AudioAssembler.prototype.toPcmBytes = function () {
    if(this.retainedSamples!==this.seen_size)throw new Error('完整录音已写入App本地文件，请从“我的录音”导出');
    var total = new Int16Array(this.pcmLength());
    var off = 0;
    for (var i = 0; i < this.chunks.length; i++) {
      var c = this.chunks[i];
      if (off + c.length > total.length) break;   // never write past the span
      total.set(c, off);
      off += c.length;
    }
    return new Uint8Array(total.buffer);
  };
  AudioAssembler.prototype.toWav = function () { return buildWav(this.toPcmBytes(), this.rate, 16, 1); };
  AudioAssembler.prototype.summary = function () {
    var samples = this.pcmLength();
    return {
      frames: this.frames, samples: samples,
      duration_s: samples / this.rate,
      gap_events: this.gap_events,
      reported_gap_samples: this.reported_gap_samples,
      inserted_silence_samples: this.inserted_silence,
      duplicated_frames: this.duplicate_frames,
      replayed_samples: this.replayed_samples,
      rejected_frames: this.rejected_frames,
      out_of_order_frames: this.out_of_order,
      flushed: this.flushed,
      complete: this.gap_events === 0
    };
  };

  return {
    PROTOCOL_NAME: PROTOCOL_NAME, VER: VER, SOF: SOF, HEADER_LEN: HEADER_LEN,
    CRC_LEN: CRC_LEN, MAX_PAYLOAD: MAX_PAYLOAD, ACK_FLAG: ACK_FLAG,
    ACK_TIMEOUT_MS: ACK_TIMEOUT_MS, ACK_RETRIES: ACK_RETRIES,
    AUDIO_SAMPLES_PER_FRAME: AUDIO_SAMPLES_PER_FRAME,
    AUDIO_FRAMES_PER_SECOND: AUDIO_FRAMES_PER_SECOND, AUDIO_RATE_HZ: AUDIO_RATE_HZ,
    SCORE_MAGIC: SCORE_MAGIC, SCORE_VERSION: SCORE_VERSION,
    SCORE_HEADER_LEN: SCORE_HEADER_LEN,
    TICKS_PER_BEAT_DEFAULT: TICKS_PER_BEAT_DEFAULT,
    SCORE_NAME_MAX: SCORE_NAME_MAX, WAV_HEADER_LEN: WAV_HEADER_LEN,
    SCORE_EVENTS_FORMAT_MAX: SCORE_EVENTS_FORMAT_MAX,
    BOARD_MAX_SCORE_BYTES: BOARD_MAX_SCORE_BYTES,
    BOARD_MAX_SCORE_EVENTS: BOARD_MAX_SCORE_EVENTS,
    SCORE_BPM_MIN: SCORE_BPM_MIN, SCORE_BPM_MAX: SCORE_BPM_MAX,
    SCORE_PPQ_MIN: SCORE_PPQ_MIN, SCORE_PPQ_MAX: SCORE_PPQ_MAX,
    AUDIO_SAMPLES_PER_FRAME_MAX: AUDIO_SAMPLES_PER_FRAME_MAX,
    T: T, TYPE_NAMES: TYPE_NAMES, TLV: TLV,
    ACK_REQUIRED: ACK_REQUIRED, ACK_NEVER_REQUESTED: ACK_NEVER_REQUESTED,
    AckStatus: AckStatus, ACK_STATUS_NAME: ACK_STATUS_NAME,
    RecCmd: RecCmd, RecState: RecState, REC_STATE_NAME: REC_STATE_NAME,
    ScoreCmd: ScoreCmd, LoopMode: LoopMode,
    PARAM_ID: PARAM_ID, PARAM_NAME: PARAM_NAME, PARAM_ALIAS: PARAM_ALIAS,
    PARAM_INFO: PARAM_INFO, ParamKind: ParamKind,
    FPGA_PARAMS: FPGA_PARAMS, ESP_PARAMS: ESP_PARAMS,
    paramWritable: paramWritable, paramIsProvisioning: paramIsProvisioning,
    paramLabel: paramLabel, paramRangeText: paramRangeText,
    crc16: crc16, crc16Check: crc16Check,
    crc32Ieee: crc32Ieee, crc32Check: crc32Check,
    encodeFrame: encodeFrame, FrameParser: FrameParser, SeqTracker: SeqTracker,
    packKeymap: packKeymap, parseKeymap: parseKeymap,
    packParamSet: packParamSet, parseParamSet: parseParamSet, packParamGet: packParamGet,
    parseParamResult: parseParamResult, parseParamRsp: parseParamRsp,
    parseAck: parseAck, encodeAck: encodeAck,
    packParamRsp: packParamRsp, packParamResult: packParamResult, parseAudioData: parseAudioData, parseAudioGap: parseAudioGap,
    parseStatsRsp: parseStatsRsp, packLoopbackCtrl: packLoopbackCtrl,
    packLoopbackData: packLoopbackData, packRecCtrl: packRecCtrl,
    packScoreCtrl: packScoreCtrl,
    utf8Bytes: utf8Bytes, utf8ByteLength: utf8ByteLength,
    parseTlv: parseTlv, parseStatusTlvs: parseStatusTlvs, toSigned32: toSigned32,
    packScore: packScore, parseScore: parseScore,
    buildScoreContainer: buildScoreContainer,
    packScoreBegin: packScoreBegin, packScoreChunk: packScoreChunk,
    packScoreEnd: packScoreEnd, SCORE_CHUNK_DATA_MAX: SCORE_CHUNK_DATA_MAX,
    wavHeader: wavHeader, buildWav: buildWav, parseWav: parseWav,
    noteName: noteName, AudioAssembler: AudioAssembler
  };
});
