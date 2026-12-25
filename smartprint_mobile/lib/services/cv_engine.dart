import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Normalized 2D point in `[0..1]` image coordinates.
class NormPoint {
  final double x;
  final double y;

  const NormPoint(this.x, this.y);

  NormPoint clamp01() => NormPoint(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0));

  double distanceTo(NormPoint other) {
    final dx = x - other.x;
    final dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  Map<String, double> toMap() => {'x': x, 'y': y};
}

/// Ordered quadrilateral corners: top-left, top-right, bottom-right, bottom-left.
class DocumentQuad {
  final NormPoint tl;
  final NormPoint tr;
  final NormPoint br;
  final NormPoint bl;
  final double confidence; // 0..1

  const DocumentQuad({
    required this.tl,
    required this.tr,
    required this.br,
    required this.bl,
    this.confidence = 1.0,
  });

  static const DocumentQuad fullFrame = DocumentQuad(
    tl: NormPoint(0.0, 0.0),
    tr: NormPoint(1.0, 0.0),
    br: NormPoint(1.0, 1.0),
    bl: NormPoint(0.0, 1.0),
    confidence: 0.0,
  );

  List<NormPoint> get points => [tl, tr, br, bl];

  bool get isFullFrame =>
      tl.x <= 0.01 &&
      tl.y <= 0.01 &&
      tr.x >= 0.99 &&
      tr.y <= 0.01 &&
      br.x >= 0.99 &&
      br.y >= 0.99 &&
      bl.x <= 0.01 &&
      bl.y >= 0.99;

  double get area {
    final pts = points;
    double sum = 0.0;
    for (int i = 0; i < 4; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % 4];
      sum += (a.x * b.y) - (b.x * a.y);
    }
    return sum.abs() * 0.5;
  }

  DocumentQuad copyWithCorner(int index, NormPoint value) {
    final c = value.clamp01();
    switch (index) {
      case 0:
        return DocumentQuad(tl: c, tr: tr, br: br, bl: bl, confidence: 1.0);
      case 1:
        return DocumentQuad(tl: tl, tr: c, br: br, bl: bl, confidence: 1.0);
      case 2:
        return DocumentQuad(tl: tl, tr: tr, br: c, bl: bl, confidence: 1.0);
      case 3:
        return DocumentQuad(tl: tl, tr: tr, br: br, bl: c, confidence: 1.0);
      default:
        return this;
    }
  }

  DocumentQuad normalizedOrder() {
    final pts = List<NormPoint>.from(points);
    pts.sort((a, b) => (a.x + a.y).compareTo(b.x + b.y));
    final tlP = pts.first;
    final brP = pts.last;
    final rem = pts.sublist(1, 3);
    rem.sort((a, b) => (a.y - a.x).compareTo(b.y - b.x));
    return DocumentQuad(
      tl: tlP.clamp01(),
      tr: rem.first.clamp01(),
      br: brP.clamp01(),
      bl: rem.last.clamp01(),
      confidence: confidence,
    );
  }

  double estimatedAspect(double imgW, double imgH) {
    double dist(NormPoint a, NormPoint b) {
      final dx = (a.x - b.x) * imgW;
      final dy = (a.y - b.y) * imgH;
      return math.sqrt(dx * dx + dy * dy);
    }

    final topW = dist(tl, tr);
    final botW = dist(bl, br);
    final leftH = dist(tl, bl);
    final rightH = dist(tr, br);
    final avgW = (topW + botW) * 0.5;
    final avgH = math.max(1.0, (leftH + rightH) * 0.5);
    return avgW / avgH;
  }
}

/// High-accuracy pure-Dart Computer Vision engine for SmartScan & Aadhaar cards.
/// Uses RGB border-contrast + Sobel gradients + noise-suppressed foreground mask +
/// trimmed straight-line edge fitting & intersection so random desk/shadow noise
/// never pulls corners off the real document or card.
class CvEngine {
  static DocumentQuad detectDocumentQuad(
    img.Image source, {
    bool preferCardAspect = false,
  }) {
    final baked = img.bakeOrientation(source);
    const targetMax = 280;
    final scale = targetMax / math.max(baked.width, baked.height);
    final aw = math.max(40, (baked.width * scale).round());
    final ah = math.max(40, (baked.height * scale).round());
    final small = scale < 1.0
        ? img.copyResize(baked, width: aw, height: ah, interpolation: img.Interpolation.average)
        : baked;

    final w = small.width;
    final h = small.height;
    final rBuf = Float32List(w * h);
    final gBuf = Float32List(w * h);
    final bBuf = Float32List(w * h);
    final lum = Float32List(w * h);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final px = small.getPixel(x, y);
        final i = y * w + x;
        rBuf[i] = px.r.toDouble();
        gBuf[i] = px.g.toDouble();
        bBuf[i] = px.b.toDouble();
        lum[i] = 0.299 * rBuf[i] + 0.587 * gBuf[i] + 0.114 * bBuf[i];
      }
    }

    // Estimate median-like background RGB from the outer 3.5% frame ring
    final ring = math.max(3, (math.min(w, h) * 0.035).round());
    double sumR = 0, sumG = 0, sumB = 0;
    int bgCnt = 0;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (x < ring || x >= w - ring || y < ring || y >= h - ring) {
          final i = y * w + x;
          sumR += rBuf[i];
          sumG += gBuf[i];
          sumB += bBuf[i];
          bgCnt++;
        }
      }
    }
    final bgR = bgCnt > 0 ? sumR / bgCnt : 128.0;
    final bgG = bgCnt > 0 ? sumG / bgCnt : 128.0;
    final bgB = bgCnt > 0 ? sumB / bgCnt : 128.0;

    // Border RGB spread (adaptive threshold handles textured wood/cloth desks!)
    double spreadSum = 0;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (x < ring || x >= w - ring || y < ring || y >= h - ring) {
          final i = y * w + x;
          final d = math.sqrt(
            (rBuf[i] - bgR) * (rBuf[i] - bgR) +
                (gBuf[i] - bgG) * (gBuf[i] - bgG) +
                (bBuf[i] - bgB) * (bBuf[i] - bgB),
          );
          spreadSum += d;
        }
      }
    }
    final avgBgSpread = bgCnt > 0 ? spreadSum / bgCnt : 12.0;
    final colorDistThresh = math.max(preferCardAspect ? 24.0 : 30.0, avgBgSpread * 1.9);

    // 3x3 Sobel gradient on luminance
    final grad = Float32List(w * h);
    double gradSum = 0;
    for (int y = 1; y < h - 1; y++) {
      for (int x = 1; x < w - 1; x++) {
        final gx = -lum[(y - 1) * w + (x - 1)] +
            lum[(y - 1) * w + (x + 1)] -
            2.0 * lum[y * w + (x - 1)] +
            2.0 * lum[y * w + (x + 1)] -
            lum[(y + 1) * w + (x - 1)] +
            lum[(y + 1) * w + (x + 1)];
        final gy = -lum[(y - 1) * w + (x - 1)] -
            2.0 * lum[(y - 1) * w + x] -
            lum[(y - 1) * w + (x + 1)] +
            lum[(y + 1) * w + (x - 1)] +
            2.0 * lum[(y + 1) * w + x] +
            lum[(y + 1) * w + (x + 1)];
        final m = math.sqrt(gx * gx + gy * gy);
        grad[y * w + x] = m;
        gradSum += m;
      }
    }
    final meanGrad = gradSum / math.max(1, (w - 2) * (h - 2));
    final edgeThresh = math.max(36.0, meanGrad * 1.95);

    // Build initial foreground mask combining RGB contrast OR strong edges inside frame
    final rawMask = Uint8List(w * h);
    final padX = math.max(2, (w * 0.015).round());
    final padY = math.max(2, (h * 0.015).round());
    for (int y = padY; y < h - padY; y++) {
      for (int x = padX; x < w - padX; x++) {
        final i = y * w + x;
        final cDist = math.sqrt(
          (rBuf[i] - bgR) * (rBuf[i] - bgR) +
              (gBuf[i] - bgG) * (gBuf[i] - bgG) +
              (bBuf[i] - bgB) * (bBuf[i] - bgB),
        );
        if (cDist > colorDistThresh || (grad[i] > edgeThresh && cDist > colorDistThresh * 0.55)) {
          rawMask[i] = 1;
        }
      }
    }

    // 3x3 morphological majority filter (removes isolated specks & fills tiny gaps)
    final fg = Uint8List(w * h);
    int fgCount = 0;
    for (int y = 1; y < h - 1; y++) {
      for (int x = 1; x < w - 1; x++) {
        int s = 0;
        for (int dy = -1; dy <= 1; dy++) {
          for (int dx = -1; dx <= 1; dx++) {
            s += rawMask[(y + dy) * w + (x + dx)];
          }
        }
        if (s >= 5) {
          fg[y * w + x] = 1;
          fgCount++;
        }
      }
    }

    if (fgCount < (w * h * 0.10)) {
      return DocumentQuad.fullFrame;
    }

    // Collect top, bottom, left, right envelope boundary points for line fitting
    final topPts = <math.Point<double>>[];
    final botPts = <math.Point<double>>[];
    for (int x = (w * 0.12).round(); x < (w * 0.88).round(); x += 2) {
      int topY = -1;
      int botY = -1;
      for (int y = padY; y < h - padY; y++) {
        if (fg[y * w + x] == 1) {
          topY = y;
          break;
        }
      }
      for (int y = h - padY - 1; y >= padY; y--) {
        if (fg[y * w + x] == 1) {
          botY = y;
          break;
        }
      }
      if (topY > 0 && botY > topY + h * 0.18) {
        topPts.add(math.Point(x.toDouble(), topY.toDouble()));
        botPts.add(math.Point(x.toDouble(), botY.toDouble()));
      }
    }

    final leftPts = <math.Point<double>>[];
    final rightPts = <math.Point<double>>[];
    for (int y = (h * 0.12).round(); y < (h * 0.88).round(); y += 2) {
      int lx = -1;
      int rx = -1;
      for (int x = padX; x < w - padX; x++) {
        if (fg[y * w + x] == 1) {
          lx = x;
          break;
        }
      }
      for (int x = w - padX - 1; x >= padX; x--) {
        if (fg[y * w + x] == 1) {
          rx = x;
          break;
        }
      }
      if (lx > 0 && rx > lx + w * 0.18) {
        leftPts.add(math.Point(y.toDouble(), lx.toDouble()));
        rightPts.add(math.Point(y.toDouble(), rx.toDouble()));
      }
    }

    if (topPts.length < 10 || botPts.length < 10 || leftPts.length < 10 || rightPts.length < 10) {
      return DocumentQuad.fullFrame;
    }

    // Robust trimmed least-squares lines:
    // y = mTop * x + cTop,  y = mBot * x + cBot
    // x = mLeft * y + cLeft, x = mRight * y + cRight
    final topLine = _fitTrimmedLine(topPts);
    final botLine = _fitTrimmedLine(botPts);
    final leftLine = _fitTrimmedLine(leftPts);
    final rightLine = _fitTrimmedLine(rightPts);

    NormPoint? intersect(
      ({double m, double c}) hLine, // y = m*x + c
      ({double m, double c}) vLine, // x = m*y + c
    ) {
      final denom = 1.0 - hLine.m * vLine.m;
      if (denom.abs() < 1e-4) return null;
      final x = (vLine.m * hLine.c + vLine.c) / denom;
      final y = hLine.m * x + hLine.c;
      return NormPoint(x / w, y / h);
    }

    final tl = intersect(topLine, leftLine);
    final tr = intersect(topLine, rightLine);
    final br = intersect(botLine, rightLine);
    final bl = intersect(botLine, leftLine);

    if (tl == null || tr == null || br == null || bl == null) {
      return DocumentQuad.fullFrame;
    }

    var quad = DocumentQuad(tl: tl, tr: tr, br: br, bl: bl).normalizedOrder();
    final area = quad.area;
    if (area < 0.14 || area > 0.96) {
      return DocumentQuad.fullFrame;
    }

    // Slight outward expansion (0.6% cards / 1% docs) so borders/QR never clip
    quad = _expandQuad(quad, preferCardAspect ? 0.006 : 0.01);

    double conf = (fgCount / (w * h * 0.6)).clamp(0.35, 0.92);
    if (preferCardAspect) {
      final est = quad.estimatedAspect(baked.width.toDouble(), baked.height.toDouble());
      final cardDiff = (math.max(est, 1.0 / math.max(0.01, est)) - 1.585).abs();
      if (cardDiff < 0.35) {
        conf = math.min(0.98, conf + 0.2);
      } else if (cardDiff > 1.0) {
        conf *= 0.65;
      }
    }

    return DocumentQuad(
      tl: quad.tl,
      tr: quad.tr,
      br: quad.br,
      bl: quad.bl,
      confidence: conf.clamp(0.0, 1.0),
    );
  }

  /// Fits `dep = m * ind + c` with 1 outlier-trimming pass so shadows/thumbs don't skew edges.
  static ({double m, double c}) _fitTrimmedLine(List<math.Point<double>> pts) {
    ({double m, double c}) ols(List<math.Point<double>> list) {
      double sx = 0, sy = 0, sxx = 0, sxy = 0;
      for (final p in list) {
        sx += p.x;
        sy += p.y;
        sxx += p.x * p.x;
        sxy += p.x * p.y;
      }
      final n = list.length.toDouble();
      final denom = n * sxx - sx * sx;
      if (denom.abs() < 1e-6) return (m: 0.0, c: sy / math.max(1.0, n));
      final m = (n * sxy - sx * sy) / denom;
      final c = (sy - m * sx) / n;
      return (m: m, c: c);
    }

    final pass1 = ols(pts);
    final withErr = pts
        .map((p) => (p: p, err: (p.y - (pass1.m * p.x + pass1.c)).abs()))
        .toList()
      ..sort((a, b) => a.err.compareTo(b.err));
    final keepN = math.max(6, (withErr.length * 0.72).round());
    final inliers = withErr.take(keepN).map((e) => e.p).toList();
    return ols(inliers);
  }

  static DocumentQuad _expandQuad(DocumentQuad q, double amount) {
    final cx = (q.tl.x + q.tr.x + q.br.x + q.bl.x) * 0.25;
    final cy = (q.tl.y + q.tr.y + q.br.y + q.bl.y) * 0.25;
    NormPoint push(NormPoint p) {
      final dx = p.x - cx;
      final dy = p.y - cy;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-5) return p;
      return NormPoint(p.x + (dx / len) * amount, p.y + (dy / len) * amount).clamp01();
    }

    return DocumentQuad(
      tl: push(q.tl),
      tr: push(q.tr),
      br: push(q.br),
      bl: push(q.bl),
      confidence: q.confidence,
    );
  }

  /// Solves the 3x3 projective homography H such that `H * dst = src`.
  static List<double>? computeHomography({
    required List<NormPoint> dstPts,
    required List<NormPoint> srcPts,
  }) {
    if (dstPts.length != 4 || srcPts.length != 4) return null;

    final a = List.generate(8, (_) => Float64List(9));
    for (int i = 0; i < 4; i++) {
      final x = dstPts[i].x;
      final y = dstPts[i].y;
      final u = srcPts[i].x;
      final v = srcPts[i].y;

      final r0 = i * 2;
      a[r0][0] = x;
      a[r0][1] = y;
      a[r0][2] = 1.0;
      a[r0][3] = 0.0;
      a[r0][4] = 0.0;
      a[r0][5] = 0.0;
      a[r0][6] = -u * x;
      a[r0][7] = -u * y;
      a[r0][8] = u;

      final r1 = r0 + 1;
      a[r1][0] = 0.0;
      a[r1][1] = 0.0;
      a[r1][2] = 0.0;
      a[r1][3] = x;
      a[r1][4] = y;
      a[r1][5] = 1.0;
      a[r1][6] = -v * x;
      a[r1][7] = -v * y;
      a[r1][8] = v;
    }

    for (int col = 0; col < 8; col++) {
      int pivot = col;
      double maxVal = a[col][col].abs();
      for (int row = col + 1; row < 8; row++) {
        final v = a[row][col].abs();
        if (v > maxVal) {
          maxVal = v;
          pivot = row;
        }
      }
      if (maxVal < 1e-10) return null;
      if (pivot != col) {
        final tmp = a[col];
        a[col] = a[pivot];
        a[pivot] = tmp;
      }

      final diag = a[col][col];
      for (int k = col; k <= 8; k++) {
        a[col][k] /= diag;
      }
      for (int row = 0; row < 8; row++) {
        if (row == col) continue;
        final factor = a[row][col];
        if (factor == 0.0) continue;
        for (int k = col; k <= 8; k++) {
          a[row][k] -= factor * a[col][k];
        }
      }
    }

    return [
      a[0][8], a[1][8], a[2][8],
      a[3][8], a[4][8], a[5][8],
      a[6][8], a[7][8], 1.0,
    ];
  }

  /// Warps the quadrilateral region from [source] into a flat upright rectangle
  /// using exact inverse homography + bilinear interpolation.
  static img.Image warpPerspective(
    img.Image source,
    DocumentQuad quad, {
    int maxDimension = 2000,
    double? forcedAspect,
  }) {
    final src = img.bakeOrientation(source);
    if (quad.isFullFrame) return src;

    final sw = src.width.toDouble();
    final sh = src.height.toDouble();
    final ordered = quad.normalizedOrder();

    // Fast-path exact upright rectangle crop (< 15ms, avoids expensive per-pixel warp)
    final isAxisRect = (ordered.tl.y - ordered.tr.y).abs() < 0.008 &&
        (ordered.bl.y - ordered.br.y).abs() < 0.008 &&
        (ordered.tl.x - ordered.bl.x).abs() < 0.008 &&
        (ordered.tr.x - ordered.br.x).abs() < 0.008;
    if (isAxisRect) {
      final rx = (math.min(ordered.tl.x, ordered.bl.x) * (sw - 1)).round().clamp(0, src.width - 2);
      final ry = (math.min(ordered.tl.y, ordered.tr.y) * (sh - 1)).round().clamp(0, src.height - 2);
      final rx2 = (math.max(ordered.tr.x, ordered.br.x) * (sw - 1)).round().clamp(rx + 2, src.width);
      final ry2 = (math.max(ordered.bl.y, ordered.br.y) * (sh - 1)).round().clamp(ry + 2, src.height);
      var cropped = img.copyCrop(src, x: rx, y: ry, width: rx2 - rx, height: ry2 - ry);
      if (math.max(cropped.width, cropped.height) > maxDimension) {
        cropped = cropped.width >= cropped.height
            ? img.copyResize(cropped, width: maxDimension, interpolation: img.Interpolation.linear)
            : img.copyResize(cropped, height: maxDimension, interpolation: img.Interpolation.linear);
      }
      return cropped;
    }

    final srcPx = [
      NormPoint(ordered.tl.x * (sw - 1), ordered.tl.y * (sh - 1)),
      NormPoint(ordered.tr.x * (sw - 1), ordered.tr.y * (sh - 1)),
      NormPoint(ordered.br.x * (sw - 1), ordered.br.y * (sh - 1)),
      NormPoint(ordered.bl.x * (sw - 1), ordered.bl.y * (sh - 1)),
    ];

    final topW = srcPx[0].distanceTo(srcPx[1]);
    final botW = srcPx[3].distanceTo(srcPx[2]);
    final leftH = srcPx[0].distanceTo(srcPx[3]);
    final rightH = srcPx[1].distanceTo(srcPx[2]);

    double outW = math.max(topW, botW);
    double outH = math.max(leftH, rightH);

    if (forcedAspect != null && forcedAspect > 0) {
      if (outW >= outH) {
        outH = outW / forcedAspect;
      } else {
        outW = outH / forcedAspect;
      }
    }

    final longest = math.max(outW, outH);
    if (longest > maxDimension) {
      final s = maxDimension / longest;
      outW *= s;
      outH *= s;
    }

    final dw = math.max(16, outW.round());
    final dh = math.max(16, outH.round());

    final dstPx = [
      const NormPoint(0.0, 0.0),
      NormPoint((dw - 1).toDouble(), 0.0),
      NormPoint((dw - 1).toDouble(), (dh - 1).toDouble()),
      NormPoint(0.0, (dh - 1).toDouble()),
    ];

    final hMat = computeHomography(dstPts: dstPx, srcPts: srcPx);
    if (hMat == null) return src;

    final out = img.Image(width: dw, height: dh);
    final h00 = hMat[0], h01 = hMat[1], h02 = hMat[2];
    final h10 = hMat[3], h11 = hMat[4], h12 = hMat[5];
    final h20 = hMat[6], h21 = hMat[7], h22 = hMat[8];
    final maxX = src.width - 1;
    final maxY = src.height - 1;

    for (int y = 0; y < dh; y++) {
      for (int x = 0; x < dw; x++) {
        final denom = h20 * x + h21 * y + h22;
        if (denom.abs() < 1e-8) continue;
        final sx = (h00 * x + h01 * y + h02) / denom;
        final sy = (h10 * x + h11 * y + h12) / denom;

        if (sx < 0 || sy < 0 || sx > maxX || sy > maxY) {
          out.setPixelRgba(x, y, 255, 255, 255, 255);
          continue;
        }

        final x0 = sx.floor();
        final y0 = sy.floor();
        final x1 = math.min(maxX, x0 + 1);
        final y1 = math.min(maxY, y0 + 1);
        final fx = sx - x0;
        final fy = sy - y0;

        final p00 = src.getPixel(x0, y0);
        final p10 = src.getPixel(x1, y0);
        final p01 = src.getPixel(x0, y1);
        final p11 = src.getPixel(x1, y1);

        final w00 = (1 - fx) * (1 - fy);
        final w10 = fx * (1 - fy);
        final w01 = (1 - fx) * fy;
        final w11 = fx * fy;

        final r = (p00.r * w00 + p10.r * w10 + p01.r * w01 + p11.r * w11).round().clamp(0, 255);
        final g = (p00.g * w00 + p10.g * w10 + p01.g * w01 + p11.g * w11).round().clamp(0, 255);
        final b = (p00.b * w00 + p10.b * w10 + p01.b * w01 + p11.b * w11).round().clamp(0, 255);
        out.setPixelRgba(x, y, r, g, b, 255);
      }
    }
    return out;
  }

  static double quadStability(DocumentQuad a, DocumentQuad b) {
    final avgDist = (a.tl.distanceTo(b.tl) +
            a.tr.distanceTo(b.tr) +
            a.br.distanceTo(b.br) +
            a.bl.distanceTo(b.bl)) *
        0.25;
    return (1.0 - (avgDist / 0.08)).clamp(0.0, 1.0);
  }

  /// Arbitrary fine-angle clockwise rotation with bilinear interpolation and crisp white border fill.
  static img.Image rotateFreeAngle(img.Image src, double angleDeg) {
    if (angleDeg.abs() < 0.05) return src;
    final w = src.width;
    final h = src.height;
    final rad = angleDeg * math.pi / 180.0;
    final cosA = math.cos(rad);
    final sinA = math.sin(rad);

    final outW = (w * cosA.abs() + h * sinA.abs()).ceil().clamp(1, 4800);
    final outH = (w * sinA.abs() + h * cosA.abs()).ceil().clamp(1, 4800);

    final out = img.Image(width: outW, height: outH);
    final scx = (w - 1) * 0.5;
    final scy = (h - 1) * 0.5;
    final dcx = (outW - 1) * 0.5;
    final dcy = (outH - 1) * 0.5;

    for (int y = 0; y < outH; y++) {
      final dy = y - dcy;
      for (int x = 0; x < outW; x++) {
        final dx = x - dcx;
        final sx = dx * cosA + dy * sinA + scx;
        final sy = -dx * sinA + dy * cosA + scy;

        if (sx < 0 || sx > w - 1 || sy < 0 || sy > h - 1) {
          out.setPixelRgba(x, y, 255, 255, 255, 255);
          continue;
        }

        final x0 = sx.floor().clamp(0, w - 1);
        final y0 = sy.floor().clamp(0, h - 1);
        final x1 = math.min(w - 1, x0 + 1);
        final y1 = math.min(h - 1, y0 + 1);
        final fx = sx - x0;
        final fy = sy - y0;

        final p00 = src.getPixel(x0, y0);
        final p10 = src.getPixel(x1, y0);
        final p01 = src.getPixel(x0, y1);
        final p11 = src.getPixel(x1, y1);

        final w00 = (1 - fx) * (1 - fy);
        final w10 = fx * (1 - fy);
        final w01 = (1 - fx) * fy;
        final w11 = fx * fy;

        final r = (p00.r * w00 + p10.r * w10 + p01.r * w01 + p11.r * w11).round().clamp(0, 255);
        final g = (p00.g * w00 + p10.g * w10 + p01.g * w01 + p11.g * w11).round().clamp(0, 255);
        final b = (p00.b * w00 + p10.b * w10 + p01.b * w01 + p11.b * w11).round().clamp(0, 255);
        out.setPixelRgba(x, y, r, g, b, 255);
      }
    }
    return out;
  }
}
