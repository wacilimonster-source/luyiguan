# -*- coding: utf-8 -*-
"""Zero-dependency pure-Python ISO/IEC 18004 QR Code SVG generator.

Supports Byte mode, Error Correction Level M, Versions 1..10 (up to 213 bytes).
"""

from html import escape

# GF(256) with primitive polynomial 0x11d (x^8 + x^4 + x^3 + x^2 + 1)
_EXP = [0] * 512
_LOG = [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i] = _x
    _LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _EXP[_i] = _EXP[_i - 255]


def _gf_mul(a, b):
    if a == 0 or b == 0:
        return 0
    return _EXP[_LOG[a] + _LOG[b]]


def _poly_mul(p, q):
    res = [0] * (len(p) + len(q) - 1)
    for i, a in enumerate(p):
        if a == 0:
            continue
        for j, b in enumerate(q):
            res[i + j] ^= _gf_mul(a, b)
    return res


def _rs_gen_poly(degree):
    g = [1]
    for i in range(degree):
        g = _poly_mul(g, [1, _EXP[i]])
    return g


def _rs_encode(data, ecc_len):
    gen = _rs_gen_poly(ecc_len)
    buf = list(data) + [0] * ecc_len
    for i in range(len(data)):
        coef = buf[i]
        if coef != 0:
            for j in range(1, len(gen)):
                buf[i + j] ^= _gf_mul(gen[j], coef)
    return buf[len(data):]


# Error Correction Level M parameters for Versions 1..10:
# (total_data_cw, ecc_cw_per_block, group1_blocks, group1_data_cw, group2_blocks, group2_data_cw, alignments)
_VERSION_INFO_M = {
    1:  (16,  10, 1, 16, 0,  0, []),
    2:  (28,  16, 1, 28, 0,  0, [6, 18]),
    3:  (44,  26, 1, 44, 0,  0, [6, 22]),
    4:  (64,  18, 2, 32, 0,  0, [6, 26]),
    5:  (86,  24, 2, 43, 0,  0, [6, 30]),
    6:  (108, 16, 4, 27, 0,  0, [6, 34]),
    7:  (124, 18, 4, 31, 0,  0, [6, 22, 38]),
    8:  (154, 22, 2, 38, 2, 39, [6, 24, 42]),
    9:  (182, 22, 3, 36, 2, 37, [6, 26, 46]),
    10: (216, 26, 4, 43, 1, 44, [6, 28, 50]),
}

# Format bits (Level M = 00) masked with 101010000010010 via BCH(15,5)
_FORMAT_MASK = 0x5412


def _bch_format(mask_id):
    data = (0b00 << 3) | mask_id  # ECC level M = 00
    d = data << 10
    gen = 0x537
    for i in range(14, 9, -1):
        if d & (1 << i):
            d ^= gen << (i - 10)
    return ((data << 10) | d) ^ _FORMAT_MASK


def _bch_version(version):
    d = version << 12
    gen = 0x1F25
    for i in range(17, 11, -1):
        if d & (1 << i):
            d ^= gen << (i - 12)
    return (version << 12) | d


def _select_version(byte_len):
    for v in range(1, 11):
        total_data = _VERSION_INFO_M[v][0]
        count_bits = 8 if v <= 9 else 16
        # 4 mode bits + count_bits + 8*byte_len <= 8*total_data
        if 4 + count_bits + byte_len * 8 <= total_data * 8:
            return v
    raise ValueError("QR text too long for versions 1-10 (%d bytes)" % byte_len)


def _encode_codewords(payload_bytes, version):
    total_data, ecc_per_blk, g1_blks, g1_dcw, g2_blks, g2_dcw, _ = _VERSION_INFO_M[version]
    bits = []

    def push_bits(val, n):
        for i in range(n - 1, -1, -1):
            bits.append((val >> i) & 1)

    # Byte mode indicator: 0100
    push_bits(0b0100, 4)
    count_bits = 8 if version <= 9 else 16
    push_bits(len(payload_bytes), count_bits)
    for b in payload_bytes:
        push_bits(b, 8)

    max_bits = total_data * 8
    term_len = min(4, max_bits - len(bits))
    push_bits(0, term_len)
    while len(bits) % 8 != 0:
        bits.append(0)

    data_cw = []
    for i in range(0, len(bits), 8):
        v = 0
        for j in range(8):
            v = (v << 1) | bits[i + j]
        data_cw.append(v)

    pad_bytes = (0xEC, 0x11)
    pi = 0
    while len(data_cw) < total_data:
        data_cw.append(pad_bytes[pi & 1])
        pi += 1

    # Split into blocks and compute RS ECC
    blocks = []
    ecc_blocks = []
    pos = 0
    for _ in range(g1_blks):
        blk = data_cw[pos:pos + g1_dcw]
        blocks.append(blk)
        ecc_blocks.append(_rs_encode(blk, ecc_per_blk))
        pos += g1_dcw
    for _ in range(g2_blks):
        blk = data_cw[pos:pos + g2_dcw]
        blocks.append(blk)
        ecc_blocks.append(_rs_encode(blk, ecc_per_blk))
        pos += g2_dcw

    # Interleave data and ECC codewords
    result = []
    max_dcw = max(len(b) for b in blocks)
    for i in range(max_dcw):
        for b in blocks:
            if i < len(b):
                result.append(b[i])
    for i in range(ecc_per_blk):
        for eb in ecc_blocks:
            result.append(eb[i])
    return result


def _build_base_matrix(version):
    size = 17 + 4 * version
    mat = [[0] * size for _ in range(size)]
    func = [[False] * size for _ in range(size)]

    def set_func(r, c, val):
        if 0 <= r < size and 0 <= c < size:
            mat[r][c] = 1 if val else 0
            func[r][c] = True

    def place_finder(top, left):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = top + dr, left + dc
                if not (0 <= r < size and 0 <= c < size):
                    continue
                if 0 <= dr <= 6 and 0 <= dc <= 6:
                    on = (dr in (0, 6) or dc in (0, 6) or (2 <= dr <= 4 and 2 <= dc <= 4))
                    set_func(r, c, on)
                else:
                    set_func(r, c, False)

    place_finder(0, 0)
    place_finder(0, size - 7)
    place_finder(size - 7, 0)

    # Timing patterns
    for i in range(8, size - 8):
        set_func(6, i, i % 2 == 0)
        set_func(i, 6, i % 2 == 0)

    # Alignment patterns
    aligns = _VERSION_INFO_M[version][6]
    if aligns:
        for ar in aligns:
            for ac in aligns:
                if (ar == 6 and ac == 6) or (ar == 6 and ac == size - 7) or (ar == size - 7 and ac == 6):
                    continue
                for dr in range(-2, 3):
                    for dc in range(-2, 3):
                        on = (abs(dr) == 2 or abs(dc) == 2 or (dr == 0 and dc == 0))
                        set_func(ar + dr, ac + dc, on)

    # Reserve format info areas
    for i in range(9):
        if i != 6:
            set_func(8, i, False)
            set_func(i, 8, False)
    for i in range(8):
        set_func(8, size - 1 - i, False)
    for i in range(7):
        set_func(size - 1 - i, 8, False)

    # Dark module
    set_func(4 * version + 9, 8, True)

    # Reserve version info areas for version >= 7
    if version >= 7:
        vb = _bch_version(version)
        for i in range(18):
            bit = bool((vb >> i) & 1)
            r = i // 3
            c = size - 11 + (i % 3)
            set_func(r, c, bit)
            set_func(c, r, bit)

    return mat, func, size


def _place_data(mat, func, size, codewords):
    bits = []
    for cw in codewords:
        for i in range(7, -1, -1):
            bits.append((cw >> i) & 1)

    bi = 0
    col = size - 1
    upward = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(size - 1, -1, -1) if upward else range(size)
        for r in rows:
            for dx in (0, 1):
                c = col - dx
                if not func[r][c]:
                    mat[r][c] = bits[bi] if bi < len(bits) else 0
                    bi += 1
        upward = not upward
        col -= 2


def _mask_bit(mask_id, r, c):
    if mask_id == 0:
        return (r + c) % 2 == 0
    if mask_id == 1:
        return r % 2 == 0
    if mask_id == 2:
        return c % 3 == 0
    if mask_id == 3:
        return (r + c) % 3 == 0
    if mask_id == 4:
        return ((r // 2) + (c // 3)) % 2 == 0
    if mask_id == 5:
        return ((r * c) % 2 + (r * c) % 3) == 0
    if mask_id == 6:
        return (((r * c) % 2 + (r * c) % 3) % 2) == 0
    return (((r + c) % 2 + (r * c) % 3) % 2) == 0


def _apply_format(mat, size, mask_id):
    fmt = _bch_format(mask_id)
    # ISO/IEC 18004 MSB-first placement:
    # Copy 1 around top-left finder
    for i in range(6):
        mat[8][i] = (fmt >> (14 - i)) & 1
    mat[8][7] = (fmt >> 8) & 1
    mat[8][8] = (fmt >> 7) & 1
    mat[7][8] = (fmt >> 6) & 1
    for i in range(6):
        mat[5 - i][8] = (fmt >> (5 - i)) & 1

    # Copy 2: bottom-left (7 bits, MSB at bottom) + top-right (8 bits, LSB at right)
    for i in range(7):
        mat[size - 1 - i][8] = (fmt >> (14 - i)) & 1
    for i in range(8):
        mat[8][size - 8 + i] = (fmt >> (7 - i)) & 1
    mat[size - 8][8] = 1  # Dark module always set


def _penalty(mat, size):
    score = 0

    # Rule 1: 5+ consecutive same color in rows and cols
    for r in range(size):
        run = 1
        for c in range(1, size):
            if mat[r][c] == mat[r][c - 1]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)
    for c in range(size):
        run = 1
        for r in range(1, size):
            if mat[r][c] == mat[r - 1][c]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)

    # Rule 2: 2x2 blocks
    for r in range(size - 1):
        for c in range(size - 1):
            v = mat[r][c]
            if v == mat[r][c + 1] == mat[r + 1][c] == mat[r + 1][c + 1]:
                score += 3

    # Rule 3: Finder-like pattern
    p1 = (1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0)
    p2 = (0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1)
    for r in range(size):
        row = mat[r]
        for c in range(size - 10):
            seg = tuple(row[c:c + 11])
            if seg == p1 or seg == p2:
                score += 40
    for c in range(size):
        for r in range(size - 10):
            seg = tuple(mat[r + k][c] for k in range(11))
            if seg == p1 or seg == p2:
                score += 40

    # Rule 4: Balance of dark modules
    dark = sum(sum(row) for row in mat)
    pct = (dark * 100) / (size * size)
    prev5 = int(pct // 5) * 5
    next5 = prev5 + 5
    score += min(abs(prev5 - 50) // 5, abs(next5 - 50) // 5) * 10
    return score


def make_qr_matrix(text):
    data = text.encode("utf-8")
    version = _select_version(len(data))
    codewords = _encode_codewords(data, version)
    base_mat, func, size = _build_base_matrix(version)
    _place_data(base_mat, func, size, codewords)

    best_mat = None
    best_score = None
    for mask_id in range(8):
        cand = [row[:] for row in base_mat]
        for r in range(size):
            for c in range(size):
                if not func[r][c] and _mask_bit(mask_id, r, c):
                    cand[r][c] ^= 1
        _apply_format(cand, size, mask_id)
        sc = _penalty(cand, size)
        if best_score is None or sc < best_score:
            best_score = sc
            best_mat = cand
    return best_mat


def make_qr_svg(text, box_size=6, border=3, dark_color="#0d1017", light_color="#ffffff"):
    """Return a clean standalone SVG string encoding *text* as a QR code."""
    mat = make_qr_matrix(text)
    n = len(mat)
    total = (n + border * 2) * box_size
    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {t} {t}" width="{t}" height="{t}" '
        'shape-rendering="crispEdges" role="img" aria-label="{lbl}">'.format(
            t=total, lbl=escape("QR Code")
        ),
        '<rect width="100%" height="100%" fill="{}"/>'.format(light_color),
        '<path d="',
    ]
    path_cmds = []
    for r, row in enumerate(mat):
        y = (r + border) * box_size
        c = 0
        while c < n:
            if row[c]:
                start = c
                while c < n and row[c]:
                    c += 1
                x = (start + border) * box_size
                w = (c - start) * box_size
                path_cmds.append("M%d,%dh%dv%dh-%dz" % (x, y, w, box_size, w))
            else:
                c += 1
    parts.append("".join(path_cmds))
    parts.append('" fill="{}"/></svg>'.format(dark_color))
    return "".join(parts)
