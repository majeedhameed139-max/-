import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'models.dart';

enum FlipEdge { longEdge, shortEdge }

class PrintOptions {
  FlipEdge flip;
  bool autoMirror; // عكس مواضع الوجه الخلفي ليتطابق خلف الأمامي
  bool bw;
  PrintOptions({this.flip = FlipEdge.longEdge, this.autoMirror = true, this.bw = false});
}

Uint8List _toGray(Uint8List b) {
  final im = img.grayscale(img.decodeImage(b)!);
  return Uint8List.fromList(img.encodePng(im));
}

/// يبني ملف PDF بالأبعاد الحقيقية. only: 0 أمامي فقط، 1 خلفي فقط، null الكل.
Future<Uint8List> buildPdf({
  required List<PageItem> items,
  required bool landscape,
  required PrintOptions opt,
  int? only,
}) async {
  final pageW = landscape ? 297.0 : 210.0, pageH = landscape ? 210.0 : 297.0;
  final front = items.where((i) => !i.back).toList();
  final back = items.where((i) => i.back).toList();
  final pages = <List<PageItem>>[];
  final backFlags = <bool>[];
  if (only != 1 && (front.isNotEmpty || back.isEmpty)) {
    pages.add(front);
    backFlags.add(false);
  }
  if (only != 0 && back.isNotEmpty) {
    pages.add(back);
    backFlags.add(true);
  }

  final cache = <String, Uint8List>{};
  Future<Uint8List> bytesOf(PageItem i) async {
    if (!opt.bw) return i.bytes;
    return cache[i.id] ??= await compute(_toGray, i.bytes);
  }

  final fmt = PdfPageFormat(pageW * PdfPageFormat.mm, pageH * PdfPageFormat.mm, marginAll: 0);
  final doc = pw.Document();
  for (var p = 0; p < pages.length; p++) {
    final isBack = backFlags[p];
    final widgets = <pw.Widget>[];
    for (final i in pages[p]) {
      var x = i.x, y = i.y;
      if (isBack && opt.autoMirror) {
        if (opt.flip == FlipEdge.longEdge) {
          x = pageW - (i.x + i.w);
        } else {
          y = pageH - (i.y + i.h);
        }
      }
      final data = await bytesOf(i);
      widgets.add(pw.Positioned(
        left: x * PdfPageFormat.mm,
        top: y * PdfPageFormat.mm,
        child: pw.Transform.rotate(
          angle: -i.rotation, // تحقق من الاتجاه في أول طباعة تجريبية
          child: pw.SizedBox(
            width: i.w * PdfPageFormat.mm,
            height: i.h * PdfPageFormat.mm,
            child: pw.Image(pw.MemoryImage(data), fit: pw.BoxFit.fill),
          ),
        ),
      ));
    }
    doc.addPage(pw.Page(
        pageFormat: fmt, margin: pw.EdgeInsets.zero, build: (_) => pw.Stack(children: widgets)));
  }
  return doc.save();
}

/// عناصر تخرج عن منطقة الطباعة (هامش الطابعة بالملم). لا يُصغَّر شيء تلقائياً.
List<PageItem> outOfPrintable(List<PageItem> items, bool landscape, double margin) {
  final pw_ = landscape ? 297.0 : 210.0, ph = landscape ? 210.0 : 297.0;
  return items.where((i) {
    final c = math.cos(i.rotation).abs(), s = math.sin(i.rotation).abs();
    final bw = i.w * c + i.h * s, bh = i.w * s + i.h * c;
    final cx = i.x + i.w / 2, cy = i.y + i.h / 2;
    return cx - bw / 2 < margin - 0.01 ||
        cy - bh / 2 < margin - 0.01 ||
        cx + bw / 2 > pw_ - margin + 0.01 ||
        cy + bh / 2 > ph - margin + 0.01;
  }).toList();
}

// ---------- تصدير صور ----------
Uint8List _pngToJpg(Map m) {
  final im = img.decodeImage(m['b'] as Uint8List)!;
  final flat = img.Image(width: im.width, height: im.height)..clear(img.ColorRgb8(255, 255, 255));
  img.compositeImage(flat, im);
  return Uint8List.fromList(img.encodeJpg(flat, quality: m['q'] as int));
}

/// كل صفحة (A4) كصورة PNG أو JPG بدقة محددة.
Future<List<Uint8List>> exportPages({
  required List<PageItem> items,
  required bool landscape,
  required PrintOptions opt,
  required int dpi,
  required bool jpg,
  int quality = 92,
}) async {
  final pdf = await buildPdf(items: items, landscape: landscape, opt: opt);
  final out = <Uint8List>[];
  await for (final r in Printing.raster(pdf, dpi: dpi.toDouble())) {
    final png = await r.toPng();
    out.add(jpg ? await compute(_pngToJpg, {'b': png, 'q': quality}) : png);
  }
  return out;
}

Uint8List _itemImage(Map m) {
  var im = img.decodeImage(m['b'] as Uint8List)!;
  final dpi = m['dpi'] as int;
  im = img.copyResize(im,
      width: (m['w'] / 25.4 * dpi).round(),
      height: (m['h'] / 25.4 * dpi).round(),
      interpolation: img.Interpolation.cubic);
  final deg = (m['rot'] as double) * 180 / math.pi;
  if (deg.abs() > 0.01) im = img.copyRotate(im, angle: deg, interpolation: img.Interpolation.linear);
  if (m['jpg'] == true) {
    final flat = img.Image(width: im.width, height: im.height)..clear(img.ColorRgb8(255, 255, 255));
    img.compositeImage(flat, im);
    return Uint8List.fromList(img.encodeJpg(flat, quality: m['q'] as int));
  }
  return Uint8List.fromList(img.encodePng(im));
}

/// كل مستمسك كصورة مستقلة بحجمه الحقيقي بالملم.
Future<Uint8List> exportItem(PageItem i, {required int dpi, required bool jpg, int quality = 92}) =>
    compute(_itemImage, {
      'b': i.bytes,
      'w': i.w,
      'h': i.h,
      'rot': i.rotation,
      'dpi': dpi,
      'jpg': jpg,
      'q': quality,
    });
