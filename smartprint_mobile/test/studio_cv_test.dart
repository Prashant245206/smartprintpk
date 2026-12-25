import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:smartprint_mobile/models/document_item.dart';
import 'package:smartprint_mobile/models/printer_info.dart';
import 'package:smartprint_mobile/services/ai_photo_service.dart';
import 'package:smartprint_mobile/services/cv_engine.dart';
import 'package:smartprint_mobile/services/photo_studio_service.dart';
import 'package:smartprint_mobile/services/scanner_service.dart';

void main() {
  test('CvEngine computeHomography maps destination rectangle corners to source quad accurately', () {
    const dst = [
      NormPoint(0, 0),
      NormPoint(400, 0),
      NormPoint(400, 250),
      NormPoint(0, 250),
    ];
    const src = [
      NormPoint(40, 30),
      NormPoint(480, 50),
      NormPoint(460, 320),
      NormPoint(20, 290),
    ];
    final h = CvEngine.computeHomography(dstPts: dst, srcPts: src);
    expect(h, isNotNull);

    for (int i = 0; i < 4; i++) {
      final x = dst[i].x;
      final y = dst[i].y;
      final d = h![6] * x + h[7] * y + h[8];
      final u = (h[0] * x + h[1] * y + h[2]) / d;
      final v = (h[3] * x + h[4] * y + h[5]) / d;
      expect(u, closeTo(src[i].x, 1e-4));
      expect(v, closeTo(src[i].y, 1e-4));
    }
  });

  test('DocumentQuad normalizes scrambled corner ordering to TL, TR, BR, BL', () {
    const scrambled = DocumentQuad(
      tl: NormPoint(0.9, 0.9),
      tr: NormPoint(0.1, 0.85),
      br: NormPoint(0.12, 0.1),
      bl: NormPoint(0.88, 0.12),
    );
    final ordered = scrambled.normalizedOrder();
    expect(ordered.tl.x, closeTo(0.12, 0.001));
    expect(ordered.tl.y, closeTo(0.1, 0.001));
    expect(ordered.tr.x, closeTo(0.88, 0.001));
    expect(ordered.br.x, closeTo(0.9, 0.001));
    expect(ordered.bl.x, closeTo(0.1, 0.001));
    expect(ordered.area, greaterThan(0.5));
  });

  test('PhotoStudioService packs 1.2x1.5in (30.48x38.1mm) copies cleanly on 4x6 and A4 at exact physical mm', () {
    for (final copies in [6, 12]) {
      final plan4x6 = PhotoStudioService.computeSheetLayout(
        paperWidthMm: 101.6,
        paperHeightMm: 152.4,
        photoWidthMm: 30.48,
        photoHeightMm: 38.1,
        copies: copies,
        marginMm: 2.5,
        spacingMm: 2.0,
        autoOrientation: true,
      );
      expect(plan4x6.fitsOnPaper, isTrue);
      expect(plan4x6.maxPerSheet, greaterThanOrEqualTo(8));
      for (final sheet in plan4x6.sheets) {
        for (final r in sheet) {
          expect(r.widthMm, 30.48);
          expect(r.heightMm, 38.1);
        }
      }
    }
  });

  test('PhotoStudioService packs 35x45mm photos at EXACT physical dimensions without shrinking', () {
    for (final copies in [2, 4, 6, 8, 10, 12, 16, 20]) {
      final plan = PhotoStudioService.computeSheetLayout(
        paperWidthMm: 101.6, // 4 in
        paperHeightMm: 152.4, // 6 in
        photoWidthMm: 35.0,
        photoHeightMm: 45.0,
        copies: copies,
        marginMm: 4.0,
        spacingMm: 2.0,
        autoOrientation: true,
      );
      expect(plan.fitsOnPaper, isTrue);
      expect(plan.maxPerSheet, greaterThanOrEqualTo(6));
      final placedTotal = plan.sheets.fold<int>(0, (acc, s) => acc + s.length);
      expect(placedTotal, copies);
      for (final sheet in plan.sheets) {
        for (final rect in sheet) {
          expect(rect.widthMm, 35.0);
          expect(rect.heightMm, 45.0);
          expect(rect.xMm, greaterThanOrEqualTo(0.0));
          expect(rect.yMm, greaterThanOrEqualTo(0.0));
          expect(rect.xMm + rect.widthMm, lessThanOrEqualTo(plan.paperWidthMm + 0.01));
          expect(rect.yMm + rect.heightMm, lessThanOrEqualTo(plan.paperHeightMm + 0.01));
        }
      }
    }
  });

  test('PhotoStudioService flags oversized photo instead of silently shrinking', () {
    final plan = PhotoStudioService.computeSheetLayout(
      paperWidthMm: 101.6,
      paperHeightMm: 152.4,
      photoWidthMm: 180.0,
      photoHeightMm: 200.0,
      copies: 2,
    );
    expect(plan.fitsOnPaper, isFalse);
    expect(plan.totalSheets, 0);
  });

  test('PhotoFinishOption maps to real driver media names', () {
    const media = [
      MediaTypeInfo(name: 'Plain Paper', id: 1),
      MediaTypeInfo(name: 'Premium Glossy Photo', id: 3),
      MediaTypeInfo(name: 'Photo Matte', id: 5),
    ];
    expect(PhotoFinishOption.glossy.matchDriverMedia(media), 'Premium Glossy Photo');
    expect(PhotoFinishOption.matte.matchDriverMedia(media), 'Photo Matte');
    expect(PhotoFinishOption.semiGloss.matchDriverMedia(media), isNull);
  });

  test('PhotoEditHistory supports non-destructive undo, redo, and reset', () {
    final hist = PhotoEditHistory();
    expect(hist.canUndo, isFalse);
    hist.push(hist.current.copyWith(brightness: 15));
    hist.push(hist.current.copyWith(contrast: 20));
    expect(hist.canUndo, isTrue);
    expect(hist.current.brightness, 15);
    expect(hist.current.contrast, 20);

    final u = hist.undo();
    expect(u.brightness, 15);
    expect(u.contrast, 0);
    expect(hist.canRedo, isTrue);

    final r = hist.redo();
    expect(r.contrast, 20);

    final res = hist.reset();
    expect(res.hasEnhancements, isFalse);
    expect(hist.canUndo, isTrue);
  });

  test('DocumentItem infers category cleanly for backward-compatible saved docs', () {
    final legacy = DocumentItem.fromJson({
      'id': 'd1',
      'name': 'aadhaar_both_sides.pdf',
      'path': '/tmp/a.pdf',
      'extension': 'pdf',
      'size_bytes': 2048,
      'added_at': '2026-01-01T00:00:00.000',
    });
    expect(legacy.category, 'aadhaar');
    expect(legacy.categoryLabel, 'ID Card');
  });

  test('e-Aadhaar shop strip constants match 6.7 x 2.23 inches exactly', () {
    expect(kEAadhaarStripWidthIn, 6.7);
    expect(kEAadhaarStripHeightIn, 2.23);
    expect(kEAadhaarStripWidthMm, closeTo(170.18, 0.05));
    expect(kEAadhaarStripHeightMm, closeTo(56.64, 0.05));
    expect(kEAadhaarStripAspect, closeTo(3.004, 0.01));
  });

  test('Photo Studio shop defaults use thin black border and white cutout background', () {
    const p = PhotoEditParams();
    expect(p.borderStyle, PhotoBorderStyle.black);
    expect(p.effectiveBorderColorArgb, 0xFF000000);
    expect(p.borderThicknessMm, closeTo(0.35, 0.01));
    expect(p.backgroundColorArgb, 0xFFFFFFFF);
    expect(AiProviderMeta.fromId('removebg'), AiProvider.removebg);
    expect(AiProviderMeta.fromId('gemini'), AiProvider.gemini);
    expect(AiProviderMeta.fromId('openai'), AiProvider.openai);
  });

  test('PhotoStudioService.computeSheetLayout places photos at top of page by default', () {
    final topPlan = PhotoStudioService.computeSheetLayout(
      paperWidthMm: 210.0,
      paperHeightMm: 297.0,
      photoWidthMm: 30.48,
      photoHeightMm: 38.1,
      copies: 6,
      marginMm: 2.5,
      spacingMm: 2.0,
    );
    expect(topPlan.fitsOnPaper, isTrue);
    expect(topPlan.sheets.first.first.yMm, closeTo(2.5, 0.01));

    final centerPlan = PhotoStudioService.computeSheetLayout(
      paperWidthMm: 210.0,
      paperHeightMm: 297.0,
      photoWidthMm: 30.48,
      photoHeightMm: 38.1,
      copies: 6,
      marginMm: 2.5,
      spacingMm: 2.0,
      alignTop: false,
    );
    expect(centerPlan.sheets.first.first.yMm, greaterThan(50.0));
  });

  test('CvEngine.rotateFreeAngle rotates cleanly with expanded white-filled corners', () {
    final src = img.Image(width: 80, height: 40);
    for (final px in src) {
      px.r = 20;
      px.g = 40;
      px.b = 120;
      px.a = 255;
    }

    final same = CvEngine.rotateFreeAngle(src, 0.01);
    expect(same.width, 80);
    expect(same.height, 40);

    final rot = CvEngine.rotateFreeAngle(src, 15.0);
    expect(rot.width, greaterThan(80));
    expect(rot.height, greaterThan(40));

    final corner = rot.getPixel(0, 0);
    expect(corner.r, 255);
    expect(corner.g, 255);
    expect(corner.b, 255);

    final center = rot.getPixel(rot.width ~/ 2, rot.height ~/ 2);
    expect(center.b, greaterThan(100));
  });
}
