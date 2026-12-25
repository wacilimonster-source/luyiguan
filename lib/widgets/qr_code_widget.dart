import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Pure-Dart ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level M, Versions 1..15).
/// Zero external dependencies; matches the verified Python implementation in `qr_svg.py`.
class QrCodeEncoder {
  static final List<int> _exp = List<int>.filled(512, 0);
  static final List<int> _log = List<int>.filled(256, 0);
  static bool _tablesReady = false;

  static void _ensureTables() {
    if (_tablesReady) return;
    var x = 1;
    for (var i = 0; i < 255; i++) {
      _exp[i] = x;
      _log[x] = i;
      x <<= 1;
      if ((x & 0x100) != 0) x ^= 0x11D;
    }
    for (var i = 255; i < 512; i++) {
      _exp[i] = _exp[i - 255];
    }
    _tablesReady = true;
  }

  static int _gfMul(int a, int b) =>
      (a == 0 || b == 0) ? 0 : _exp[_log[a] + _log[b]];

  static List<int> _polyMul(List<int> p, List<int> q) {
    final res = List<int>.filled(p.length + q.length - 1, 0);
    for (var i = 0; i < p.length; i++) {
      if (p[i] == 0) continue;
      for (var j = 0; j < q.length; j++) {
        res[i + j] ^= _gfMul(p[i], q[j]);
      }
    }
    return res;
  }

  static List<int> _rsGenPoly(int degree) {
    var g = <int>[1];
    for (var i = 0; i < degree; i++) {
      g = _polyMul(g, [1, _exp[i]]);
    }
    return g;
  }

  static List<int> _rsEncode(List<int> data, int eccLen) {
    final gen = _rsGenPoly(eccLen);
    final buf = List<int>.from(data)..addAll(List<int>.filled(eccLen, 0));
    for (var i = 0; i < data.length; i++) {
      final coef = buf[i];
      if (coef != 0) {
        for (var j = 1; j < gen.length; j++) {
          buf[i + j] ^= _gfMul(gen[j], coef);
        }
      }
    }
    return buf.sublist(data.length);
  }

  // (totalDataCw, eccPerBlock, g1Blocks, g1DataCw, g2Blocks, g2DataCw, alignments)
  static const Map<int, List<dynamic>> _verInfoM = {
    1: [16, 10, 1, 16, 0, 0, <int>[]],
    2: [28, 16, 1, 28, 0, 0, <int>[6, 18]],
    3: [44, 26, 1, 44, 0, 0, <int>[6, 22]],
    4: [64, 18, 2, 32, 0, 0, <int>[6, 26]],
    5: [86, 24, 2, 43, 0, 0, <int>[6, 30]],
    6: [108, 16, 4, 27, 0, 0, <int>[6, 34]],
    7: [124, 18, 4, 31, 0, 0, <int>[6, 22, 38]],
    8: [154, 22, 2, 38, 2, 39, <int>[6, 24, 42]],
    9: [182, 22, 3, 36, 2, 37, <int>[6, 26, 46]],
    10: [216, 26, 4, 43, 1, 44, <int>[6, 28, 50]],
    11: [254, 30, 1, 50, 4, 51, <int>[6, 30, 54]],
    12: [290, 22, 6, 36, 2, 37, <int>[6, 32, 58]],
    13: [334, 22, 8, 37, 1, 38, <int>[6, 34, 62]],
    14: [365, 24, 4, 40, 5, 41, <int>[6, 26, 46, 66]],
    15: [415, 24, 5, 41, 5, 42, <int>[6, 26, 48, 70]],
  };

  static int bchFormat(int maskId) {
    final data = (0 << 3) | maskId; // ECC Level M = 00
    var d = data << 10;
    const gen = 0x537;
    for (var i = 14; i >= 10; i--) {
      if ((d & (1 << i)) != 0) d ^= gen << (i - 10);
    }
    return ((data << 10) | d) ^ 0x5412;
  }

  static int _bchVersion(int version) {
    var d = version << 12;
    const gen = 0x1F25;
    for (var i = 17; i >= 12; i--) {
      if ((d & (1 << i)) != 0) d ^= gen << (i - 12);
    }
    return (version << 12) | d;
  }

  static int _selectVersion(int byteLen) {
    for (var v = 1; v <= 15; v++) {
      final totalData = _verInfoM[v]![0] as int;
      final countBits = v <= 9 ? 8 : 16;
      if (4 + countBits + byteLen * 8 <= totalData * 8) return v;
    }
    throw ArgumentError('QR text too long for versions 1-15 ($byteLen bytes)');
  }

  static List<int> _encodeCodewords(List<int> payload, int version) {
    final info = _verInfoM[version]!;
    final totalData = info[0] as int;
    final eccPerBlk = info[1] as int;
    final g1Blks = info[2] as int;
    final g1Dcw = info[3] as int;
    final g2Blks = info[4] as int;
    final g2Dcw = info[5] as int;

    final bits = <int>[];
    void pushBits(int val, int n) {
      for (var i = n - 1; i >= 0; i--) {
        bits.add((val >> i) & 1);
      }
    }

    pushBits(0x4, 4); // Byte mode
    pushBits(payload.length, version <= 9 ? 8 : 16);
    for (final b in payload) {
      pushBits(b, 8);
    }
    final maxBits = totalData * 8;
    final termLen = (maxBits - bits.length).clamp(0, 4);
    pushBits(0, termLen);
    while (bits.length % 8 != 0) {
      bits.add(0);
    }

    final dataCw = <int>[];
    for (var i = 0; i < bits.length; i += 8) {
      var v = 0;
      for (var j = 0; j < 8; j++) {
        v = (v << 1) | bits[i + j];
      }
      dataCw.add(v);
    }
    const padBytes = [0xEC, 0x11];
    var pi = 0;
    while (dataCw.length < totalData) {
      dataCw.add(padBytes[pi & 1]);
      pi++;
    }

    final blocks = <List<int>>[];
    final eccBlocks = <List<int>>[];
    var pos = 0;
    for (var i = 0; i < g1Blks; i++) {
      final blk = dataCw.sublist(pos, pos + g1Dcw);
      blocks.add(blk);
      eccBlocks.add(_rsEncode(blk, eccPerBlk));
      pos += g1Dcw;
    }
    for (var i = 0; i < g2Blks; i++) {
      final blk = dataCw.sublist(pos, pos + g2Dcw);
      blocks.add(blk);
      eccBlocks.add(_rsEncode(blk, eccPerBlk));
      pos += g2Dcw;
    }

    final out = <int>[];
    final maxDcw = blocks.map((b) => b.length).reduce((a, b) => a > b ? a : b);
    for (var i = 0; i < maxDcw; i++) {
      for (final b in blocks) {
        if (i < b.length) out.add(b[i]);
      }
    }
    for (var i = 0; i < eccPerBlk; i++) {
      for (final eb in eccBlocks) {
        out.add(eb[i]);
      }
    }
    return out;
  }

  static void applyFormat(List<List<int>> mat, int size, int maskId) {
    final fmt = bchFormat(maskId);
    // ISO/IEC 18004 MSB-first placement
    for (var i = 0; i < 6; i++) {
      mat[8][i] = (fmt >> (14 - i)) & 1;
    }
    mat[8][7] = (fmt >> 8) & 1;
    mat[8][8] = (fmt >> 7) & 1;
    mat[7][8] = (fmt >> 6) & 1;
    for (var i = 0; i < 6; i++) {
      mat[5 - i][8] = (fmt >> (5 - i)) & 1;
    }
    for (var i = 0; i < 7; i++) {
      mat[size - 1 - i][8] = (fmt >> (14 - i)) & 1;
    }
    for (var i = 0; i < 8; i++) {
      mat[8][size - 8 + i] = (fmt >> (7 - i)) & 1;
    }
    mat[size - 8][8] = 1; // dark module
  }

  static bool _maskBit(int maskId, int r, int c) {
    switch (maskId) {
      case 0:
        return (r + c) % 2 == 0;
      case 1:
        return r % 2 == 0;
      case 2:
        return c % 3 == 0;
      case 3:
        return (r + c) % 3 == 0;
      case 4:
        return ((r ~/ 2) + (c ~/ 3)) % 2 == 0;
      case 5:
        return ((r * c) % 2 + (r * c) % 3) == 0;
      case 6:
        return (((r * c) % 2 + (r * c) % 3) % 2) == 0;
      default:
        return (((r + c) % 2 + (r * c) % 3) % 2) == 0;
    }
  }

  static int _penalty(List<List<int>> mat, int size) {
    var score = 0;
    for (var r = 0; r < size; r++) {
      var run = 1;
      for (var c = 1; c < size; c++) {
        if (mat[r][c] == mat[r][c - 1]) {
          run++;
        } else {
          if (run >= 5) score += 3 + (run - 5);
          run = 1;
        }
      }
      if (run >= 5) score += 3 + (run - 5);
    }
    for (var c = 0; c < size; c++) {
      var run = 1;
      for (var r = 1; r < size; r++) {
        if (mat[r][c] == mat[r - 1][c]) {
          run++;
        } else {
          if (run >= 5) score += 3 + (run - 5);
          run = 1;
        }
      }
      if (run >= 5) score += 3 + (run - 5);
    }
    for (var r = 0; r < size - 1; r++) {
      for (var c = 0; c < size - 1; c++) {
        final v = mat[r][c];
        if (v == mat[r][c + 1] && v == mat[r + 1][c] && v == mat[r + 1][c + 1]) {
          score += 3;
        }
      }
    }
    var dark = 0;
    for (var r = 0; r < size; r++) {
      for (var c = 0; c < size; c++) {
        dark += mat[r][c];
      }
    }
    final pct = (dark * 100) / (size * size);
    final prev5 = (pct ~/ 5) * 5;
    final next5 = prev5 + 5;
    final d1 = ((prev5 - 50).abs() ~/ 5);
    final d2 = ((next5 - 50).abs() ~/ 5);
    score += (d1 < d2 ? d1 : d2) * 10;
    return score;
  }

  static List<List<bool>> encode(String text) {
    _ensureTables();
    final bytes = utf8.encode(text);
    final version = _selectVersion(bytes.length);
    final codewords = _encodeCodewords(bytes, version);
    final size = 17 + 4 * version;
    final base = List.generate(size, (_) => List<int>.filled(size, 0));
    final func = List.generate(size, (_) => List<bool>.filled(size, false));

    void setFunc(int r, int c, bool val) {
      if (r >= 0 && r < size && c >= 0 && c < size) {
        base[r][c] = val ? 1 : 0;
        func[r][c] = true;
      }
    }

    void placeFinder(int top, int left) {
      for (var dr = -1; dr <= 7; dr++) {
        for (var dc = -1; dc <= 7; dc++) {
          final r = top + dr;
          final c = left + dc;
          if (r < 0 || r >= size || c < 0 || c >= size) continue;
          if (dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6) {
            final on = dr == 0 ||
                dr == 6 ||
                dc == 0 ||
                dc == 6 ||
                (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4);
            setFunc(r, c, on);
          } else {
            setFunc(r, c, false);
          }
        }
      }
    }

    placeFinder(0, 0);
    placeFinder(0, size - 7);
    placeFinder(size - 7, 0);

    for (var i = 8; i < size - 8; i++) {
      setFunc(6, i, i % 2 == 0);
      setFunc(i, 6, i % 2 == 0);
    }

    final aligns = _verInfoM[version]![6] as List<int>;
    for (final ar in aligns) {
      for (final ac in aligns) {
        if ((ar == 6 && ac == 6) ||
            (ar == 6 && ac == size - 7) ||
            (ar == size - 7 && ac == 6)) {
          continue;
        }
        for (var dr = -2; dr <= 2; dr++) {
          for (var dc = -2; dc <= 2; dc++) {
            final on = dr.abs() == 2 || dc.abs() == 2 || (dr == 0 && dc == 0);
            base[ar + dr][ac + dc] = on ? 1 : 0;
            func[ar + dr][ac + dc] = true;
          }
        }
      }
    }

    for (var i = 0; i < 9; i++) {
      if (i != 6) {
        setFunc(8, i, false);
        setFunc(i, 8, false);
      }
    }
    for (var i = 0; i < 8; i++) {
      setFunc(8, size - 1 - i, false);
    }
    for (var i = 0; i < 7; i++) {
      setFunc(size - 1 - i, 8, false);
    }
    setFunc(4 * version + 9, 8, true);

    if (version >= 7) {
      final vb = _bchVersion(version);
      for (var i = 0; i < 18; i++) {
        final bit = ((vb >> i) & 1) == 1;
        final r = i ~/ 3;
        final c = size - 11 + (i % 3);
        setFunc(r, c, bit);
        setFunc(c, r, bit);
      }
    }

    // Place data bits
    final bits = <int>[];
    for (final cw in codewords) {
      for (var i = 7; i >= 0; i--) {
        bits.add((cw >> i) & 1);
      }
    }
    var bi = 0;
    var col = size - 1;
    var upward = true;
    while (col > 0) {
      if (col == 6) col--;
      for (var step = 0; step < size; step++) {
        final r = upward ? (size - 1 - step) : step;
        for (var dx = 0; dx < 2; dx++) {
          final c = col - dx;
          if (!func[r][c]) {
            base[r][c] = bi < bits.length ? bits[bi] : 0;
            bi++;
          }
        }
      }
      upward = !upward;
      col -= 2;
    }

    List<List<int>>? best;
    int? bestScore;
    for (var m = 0; m < 8; m++) {
      final cand = List.generate(size, (r) => List<int>.from(base[r]));
      for (var r = 0; r < size; r++) {
        for (var c = 0; c < size; c++) {
          if (!func[r][c] && _maskBit(m, r, c)) {
            cand[r][c] ^= 1;
          }
        }
      }
      applyFormat(cand, size, m);
      final sc = _penalty(cand, size);
      if (bestScore == null || sc < bestScore) {
        bestScore = sc;
        best = cand;
      }
    }

    return best!.map((row) => row.map((v) => v == 1).toList()).toList();
  }
}

class QrCodeWidget extends StatelessWidget {
  final String data;
  final double size;
  final Color foreground;
  final Color background;
  final int quietZone;

  const QrCodeWidget({
    super.key,
    required this.data,
    this.size = 200,
    this.foreground = const Color(0xFF0D1017),
    this.background = Colors.white,
    this.quietZone = 3,
  });

  @override
  Widget build(BuildContext context) {
    List<List<bool>> matrix;
    try {
      matrix = QrCodeEncoder.encode(data);
    } catch (_) {
      return Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '二维码生成失败',
              style: TextStyle(color: Colors.black54, fontSize: 12.5),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF0D1017),
                side: const BorderSide(color: Colors.black26),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              ),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: data));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制配对链接')),
                );
              },
              icon: const Icon(Icons.copy_rounded, size: 14),
              label: const Text('复制链接', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: CustomPaint(
        painter: _QrPainter(
          matrix: matrix,
          foreground: foreground,
          quietZone: quietZone,
        ),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final List<List<bool>> matrix;
  final Color foreground;
  final int quietZone;

  _QrPainter({
    required this.matrix,
    required this.foreground,
    required this.quietZone,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final n = matrix.length;
    final total = n + quietZone * 2;
    final cell = size.width / total;
    final paint = Paint()
      ..color = foreground
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;

    for (var r = 0; r < n; r++) {
      final row = matrix[r];
      var c = 0;
      while (c < n) {
        if (row[c]) {
          final start = c;
          while (c < n && row[c]) {
            c++;
          }
          final rect = Rect.fromLTWH(
            (start + quietZone) * cell,
            (r + quietZone) * cell,
            (c - start) * cell,
            cell,
          );
          canvas.drawRect(rect, paint);
        } else {
          c++;
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.matrix != matrix || oldDelegate.foreground != foreground;
}
