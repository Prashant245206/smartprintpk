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

  /// Approximate normalized polygon area (Shoelace formula).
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

  /// Ensures corners are valid convex ordering: TL, TR, BR, BL.
  DocumentQuad normalizedOrder() {
    final pts = List<NormPoint>.from(points);
    // Sum = x + y -> smallest is TL, largest is BR
    pts.sort((a, b) => (a.x + a.y).compareTo(b.x + b.y));
    final tlP = pts.first;
    final brP = pts.last;
    final rem = pts.sublist(1, 3);
    // Diff = y - x -> smallest is TR, largest is BL
    rem.sort((a, b) => (a.y - a.x).compareTo(b.y - b.x));
    return DocumentQuad(
      tl: tlP.clamp01(),
      tr: rem.first.clamp01(),
      br: brP.clamp01(),
      bl: rem.last.clamp01(),
      confidence: confidence,
    );
  }

  /// Output aspect ratio implied by edge lengths in pixel space `(w, h)`.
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

/// Pure-Dart on-device Computer Vision engine for SmartScan & Aadhaar card detection.
/// Zero cloud calls; designed to run fast inside `Isolate.run`.
class CvEngine {
  /// Detects the most likely rectangular document or card quadrilateral.
  /// Returns [DocumentQuad.fullFrame] when confidence is low so nothing is clipped.
  static DocumentQuad detectDocumentQuad(
    img.Image source, {
    bool preferCardAspect = false,
  }) {
    final baked = img.bakeOrientation(source);
    // Downscale to fast analysis buffer (~240 px longest side)
    const targetMax = 240;
    final scale = targetMax / math.max(baked.width, baked.height);
    final aw = math.max(32, (baked.width * scale).round());
    final ah = math.max(32, (baked.height * scale).round());
    final small = scale < 1.0
        ? img.copyResize(baked, width: aw, height: ah, interpolation: img.Interpolation.average)
        : baked;

    final w = small.width;
    final h = small.height;
    final lum = Float32List(w * h);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final px = small.getPixel(x, y);
        lum[y * w + x] = 0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
      }
    }

    // Estimate background color from image border ring
    double bgSum = 0.0;
    int bgCount = 0;
    final ring = math.max(2, (math.min(w, h) * 0.03).round());
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (x < ring || x >= w - ring || y < ring || y >= h - ring) {
          bgSum += lum[y * w + x];
          bgCount++;
        }
      }
    }
    final bgLum = bgCount > 0 ? bgSum / bgCount : 128.0;

    // 3x3 Sobel gradient magnitude + background contrast mask
    final grad = Float32List(w * h);
    double gradSum = 0.0;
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
        final mag = math.sqrt(gx * gx + gy * gy);
        grad[y * w + x] = mag;
        gradSum += mag;
      }
    }
    final meanGrad = gradSum / math.max(1, (w - 2) * (h - 2));
    final edgeThresh = preferCardAspect
        ? math.max(36.0, meanGrad * 1.75)
        : math.max(48.0, meanGrad * 2.15);
    final bgDiffThresh = preferCardAspect ? 19.0 : 26.0;

    // Find extreme foreground/edge points matching corners (TL, TR, BR, BL)
    // Ignore extreme 1% border to avoid frame artifacts
    final padX = math.max(2, (w * 0.015).round());
    final padY = math.max(2, (h * 0.015).round());

    double minSum = double.infinity; // TL
    double maxSum = -double.infinity; // BR
    double minDiff = double.infinity; // TR (y - x)
    double maxDiff = -double.infinity; // BL (y - x)

    NormPoint tl = const NormPoint(0, 0);
    NormPoint tr = const NormPoint(1, 0);
    NormPoint br = const NormPoint(1, 1);
    NormPoint bl = const NormPoint(0, 1);
    int strongHits = 0;

    for (int y = padY; y < h - padY; y++) {
      for (int x = padX; x < w - padX; x++) {
        final idx = y * w + x;
        final isEdge = grad[idx] > edgeThresh;
        final isDistinctBg = (lum[idx] - bgLum).abs() > bgDiffThresh;
        if (isEdge && isDistinctBg) {
          strongHits++;
          final nx = x / w;
          final ny = y / h;
          final sum = nx + ny;
          final diff = ny - nx;
          if (sum < minSum) {
            minSum = sum;
            tl = NormPoint(nx, ny);
          }
          if (sum > maxSum) {
            maxSum = sum;
            br = NormPoint(nx, ny);
          }
          if (diff < minDiff) {
            minDiff = diff;
            tr = NormPoint(nx, ny);
          }
          if (diff > maxDiff) {
            maxDiff = diff;
            bl = NormPoint(nx, ny);
          }
        }
      }
    }

    // Fallback to strong edge-only pass if background matches document edge closely
    if (strongHits < 60) {
      for (int y = padY; y < h - padY; y++) {
        for (int x = padX; x < w - padX; x++) {
          if (grad[y * w + x] > edgeThresh * 1.15) {
            strongHits++;
            final nx = x / w;
            final ny = y / h;
            final sum = nx + ny;
            final diff = ny - nx;
            if (sum < minSum) {
              minSum = sum;
              tl = NormPoint(nx, ny);
            }
            if (sum > maxSum) {
              maxSum = sum;
              br = NormPoint(nx, ny);
            }
            if (diff < minDiff) {
              minDiff = diff;
              tr = NormPoint(nx, ny);
            }
            if (diff > maxDiff) {
              maxDiff = diff;
              bl = NormPoint(nx, ny);
            }
          }
        }
      }
    }

    if (strongHits < 45) {
      return DocumentQuad.fullFrame;
    }

    var quad = DocumentQuad(tl: tl, tr: tr, br: br, bl: bl).normalizedOrder();
    final area = quad.area;

    // Reject implausibly tiny or full-noise quads
    if (area < 0.14 || area > 0.96) {
      return DocumentQuad.fullFrame;
    }

    // Tighter safe outward padding for ID cards so extra table background is removed
    // while keeping text, photo, and QR borders safely inside.
    quad = _expandQuad(quad, preferCardAspect ? 0.008 : 0.012);

    // Compute simple confidence score
    double conf = (strongHits / (w * h * 0.08)).clamp(0.25, 0.95);
    if (preferCardAspect) {
      final est = quad.estimatedAspect(baked.width.toDouble(), baked.height.toDouble());
      final cardDiff = (math.max(est, 1.0 / math.max(0.01, est)) - 1.585).abs();
      if (cardDiff < 0.45) {
        conf = math.min(0.98, conf + 0.18);
      } else if (cardDiff > 1.2) {
        conf *= 0.6;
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

  /// Solves the 3x3 projective homography H such that `H * dst = src`
  /// (inverse mapping for hole-free bilinear perspective warp).
  /// Returns a 9-element row-major matrix, or null if degenerate.
  static List<double>? computeHomography({
    required List<NormPoint> dstPts,
    required List<NormPoint> srcPts,
  }) {
    if (dstPts.length != 4 || srcPts.length != 4) return null;

    // Build 8x9 augmented matrix for H * dst = src (with h22 = 1)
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

    // Gaussian elimination with partial pivoting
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

  /// Computes a normalized stability score `[0..1]` between two consecutive
  /// corner quads (1.0 = perfectly steady). Used for SmartScan auto-capture.
  static double quadStability(DocumentQuad a, DocumentQuad b) {
    final avgDist = (a.tl.distanceTo(b.tl) +
            a.tr.distanceTo(b.tr) +
            a.br.distanceTo(b.br) +
            a.bl.distanceTo(b.bl)) *
        0.25;
    return (1.0 - (avgDist / 0.08)).clamp(0.0, 1.0);
  }
}
