import 'dart:typed_data';

/// IMA ADPCM（4bit/样本、单声道）编码/解码，用于手机→duck 的 BLE 音频流。
///
/// 16 kHz S16 单声道 = 32 KB/s，而 iOS BLE withoutResponse 实测吞吐约
/// 16.5 KB/s → 播放欠载断续。ADPCM 4bit 把需求降到 8 KB/s（2 倍余量）。
/// 流式状态（predictor/index）在整段语音内连续，每个字节含 2 个样本
/// （低 4 位 = 先到的样本）。
class ImaAdpcmEncoder {
  static const List<int> stepTable = <int>[
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41,
    45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209,
    230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876,
    963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749,
    3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630,
    9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385,
    24623, 27086, 29794, 32767,
  ];

  static const List<int> indexTable = <int>[
    -1, -1, -1, -1, 2, 4, 6, 8,
    -1, -1, -1, -1, 2, 4, 6, 8,
  ];

  int _predictor = 0;
  int _index = 0;

  /// 编码 S16_LE PCM（任意长度）→ ADPCM 字节流（约 样本数/2 字节）。
  Uint8List encode(Uint8List pcmS16le) {
    final n = pcmS16le.length ~/ 2;
    final bd = ByteData.sublistView(pcmS16le);
    final out = Uint8List((n + 1) ~/ 2);
    int? low;
    var o = 0;
    for (var i = 0; i < n; i++) {
      final sample = bd.getInt16(i * 2, Endian.little);
      final code = _encodeSample(sample);
      if (low == null) {
        low = code;
      } else {
        out[o++] = (low & 0xF) | ((code & 0xF) << 4);
        low = null;
      }
    }
    if (low != null) out[o++] = low & 0xF;
    return o == out.length ? out : Uint8List.sublistView(out, 0, o);
  }

  int _encodeSample(int sample) {
    final step = stepTable[_index];
    var diff = sample - _predictor;
    var code = 0;
    if (diff < 0) {
      code = 8;
      diff = -diff;
    }
    var delta = step >> 3;
    if (diff >= step) {
      code |= 4;
      diff -= step;
      delta += step;
    }
    if (diff >= (step >> 1)) {
      code |= 2;
      delta += step >> 1;
    }
    if (diff >= (step >> 2)) {
      code |= 1;
      delta += step >> 2;
    }
    if ((code & 8) != 0) {
      _predictor -= delta;
    } else {
      _predictor += delta;
    }
    if (_predictor > 32767) _predictor = 32767;
    if (_predictor < -32768) _predictor = -32768;
    _index += indexTable[code];
    if (_index < 0) _index = 0;
    if (_index > 88) _index = 88;
    return code;
  }
}

/// IMA ADPCM 解码器（与 duck 端 offagent_client.py 的 ImaAdpcmDecoder 同算法；
/// App 端仅用于测试/诊断）。
class ImaAdpcmDecoder {
  int _predictor = 0;
  int _index = 0;

  /// 解码 ADPCM 字节流 → S16_LE PCM。
  Uint8List decode(Uint8List data) {
    final out = Uint8List(data.length * 4);
    final bd = ByteData.sublistView(out);
    var o = 0;
    for (final byte in data) {
      for (var k = 0; k < 2; k++) {
        final code = k == 0 ? (byte & 0xF) : ((byte >> 4) & 0xF);
        final step = ImaAdpcmEncoder.stepTable[_index];
        var delta = step >> 3;
        if ((code & 4) != 0) delta += step;
        if ((code & 2) != 0) delta += step >> 1;
        if ((code & 1) != 0) delta += step >> 2;
        if ((code & 8) != 0) {
          _predictor -= delta;
        } else {
          _predictor += delta;
        }
        if (_predictor > 32767) _predictor = 32767;
        if (_predictor < -32768) _predictor = -32768;
        _index += ImaAdpcmEncoder.indexTable[code];
        if (_index < 0) _index = 0;
        if (_index > 88) _index = 88;
        bd.setInt16(o, _predictor, Endian.little);
        o += 2;
      }
    }
    return out;
  }
}
