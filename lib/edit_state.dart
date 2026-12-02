import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

/// كل التعديلات محفوظة كقيم فقط، والصورة الأصلية لا تُمس أبداً.
class EditState {
  List<double>? corners; // 8 قيم نسبية 0..1: TL, TR, BR, BL (x,y)
  int quarter = 0; // عدد تدويرات 90 درجة
  double angle = 0; // تدوير حر بالدرجات
  bool flipH = false, flipV = false;
  double cropL = 0, cropT = 0, cropR = 0, cropB = 0; // نسبة مقصوصة من كل جهة
  double? fitAspect; // قص مركزي بنسبة (العرض÷الارتفاع)
  double whiten = 0; // تبييض الخلفية 0..1
  double shadows = 0; // تفتيح الظلال 0..1
  double brightness = 0, contrast = 0, saturation = 0; // -1..1
  double sharpen = 0; // 0..1
  double denoise = 0; // 0..1
  bool gray = false;
  double radius = 0; // تقويس الحواف كنسبة من الضلع الأقصر 0..0.15

  EditState();

  EditState clone() => EditState.fromMap(toMap());

  bool get isDefault => _eq(toMap(), EditState().toMap());

  static bool _eq(Map a, Map b) => a.toString() == b.toString();

  Map<String, dynamic> toMap() => {
        'corners': corners,
        'quarter': quarter,
        'angle': angle,
        'flipH': flipH,
        'flipV': flipV,
        'cropL': cropL,
        'cropT': cropT,
        'cropR': cropR,
        'cropB': cropB,
        'fitAspect': fitAspect,
        'whiten': whiten,
        'shadows': shadows,
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'sharpen': sharpen,
        'denoise': denoise,
        'gray': gray,
        'radius': radius,
      };

  EditState.fromMap(Map m) {
    corners = (m['corners'] as List?)?.map((e) => (e as num).toDouble()).toList();
    quarter = m['quarter'];
    angle = (m['angle'] as num).toDouble();
    flipH = m['flipH'];
    flipV = m['flipV'];
    cropL = (m['cropL'] as num).toDouble();
    cropT = (m['cropT'] as num).toDouble();
    cropR = (m['cropR'] as num).toDouble();
    cropB = (m['cropB'] as num).toDouble();
    fitAspect = (m['fitAspect'] as num?)?.toDouble();
    whiten = (m['whiten'] as num).toDouble();
    shadows = (m['shadows'] as num).toDouble();
    brightness = (m['brightness'] as num).toDouble();
    contrast = (m['contrast'] as num).toDouble();
    saturation = (m['saturation'] as num).toDouble();
    sharpen = (m['sharpen'] as num).toDouble();
    denoise = (m['denoise'] as num).toDouble();
    gray = m['gray'];
    radius = (m['radius'] as num).toDouble();
  }
}

/// دالة المعالجة. تُستدعى عبر compute() حتى لا تجمّد الواجهة.
/// m = {bytes, state, maxSide?}
Uint8List processImage(Map<String, dynamic> m) {
  final st = EditState.fromMap(m['state'] as Map);
  final maxSide = m['maxSide'] as int?;
  var im = img.decodeImage(m['bytes'] as Uint8List)!;
  im = img.bakeOrientation(im);

  if (maxSide != null && math.max(im.width, im.height) > maxSide) {
    im = im.width >= im.height
        ? img.copyResize(im, width: maxSide)
        : img.copyResize(im, height: maxSide);
  }

  // 1) تصحيح المنظور
  final c = st.corners;
  if (c != null) {
    final w = im.width.toDouble(), h = im.height.toDouble();
    img.Point p(int i) => img.Point(c[i * 2] * w, c[i * 2 + 1] * h);
    double d(img.Point a, img.Point b) =>
        math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2)).toDouble();
    final tl = p(0), tr = p(1), br = p(2), bl = p(3);
    final ow = ((d(tl, tr) + d(bl, br)) / 2).round().clamp(16, 8000);
    final oh = ((d(tl, bl) + d(tr, br)) / 2).round().clamp(16, 8000);
    im = img.copyRectify(
      im,
      topLeft: tl,
      topRight: tr,
      bottomLeft: bl,
      bottomRight: br,
      interpolation: img.Interpolation.linear,
      toImage: img.Image(width: ow, height: oh, numChannels: 4),
    );
  }

  // 2) تدوير وقلب
  if (st.quarter % 4 != 0) im = img.copyRotate(im, angle: (st.quarter % 4) * 90);
  if (st.angle.abs() > 0.01) {
    im = img.copyRotate(im, angle: st.angle, interpolation: img.Interpolation.linear);
  }
  if (st.flipH) im = img.flip(im, direction: img.FlipDirection.horizontal);
  if (st.flipV) im = img.flip(im, direction: img.FlipDirection.vertical);

  // 3) القص
  if (st.cropL + st.cropT + st.cropR + st.cropB > 0) {
    final x = (st.cropL * im.width).round();
    final y = (st.cropT * im.height).round();
    final w = (im.width * (1 - st.cropL - st.cropR)).round().clamp(8, im.width - x);
    final h = (im.height * (1 - st.cropT - st.cropB)).round().clamp(8, im.height - y);
    im = img.copyCrop(im, x: x, y: y, width: w, height: h);
  }
  if (st.fitAspect != null) {
    final a = st.fitAspect!;
    var w = im.width, h = im.height;
    if (w / h > a) {
      w = (h * a).round();
    } else {
      h = (w / a).round();
    }
    im = img.copyCrop(im,
        x: (im.width - w) ~/ 2, y: (im.height - h) ~/ 2, width: w, height: h);
  }

  // 4) تحسين الصورة
  if (st.whiten > 0 || st.shadows > 0) im = _levels(im, st.whiten, st.shadows);
  if (st.brightness != 0 || st.contrast != 0 || st.saturation != 0) {
    im = img.adjustColor(
      im,
      brightness: (1 + st.brightness * 0.5).clamp(0.2, 2.0),
      contrast: (1 + st.contrast * 0.6).clamp(0.2, 2.0),
      saturation: (1 + st.saturation).clamp(0.0, 2.0),
    );
  }
  if (st.denoise > 0) {
    im = img.gaussianBlur(im, radius: (st.denoise * 2).round().clamp(1, 3));
  }
  if (st.sharpen > 0) {
    final a = st.sharpen * 1.2;
    im = img.convolution(im,
        filter: [0, -a, 0, -a, 1 + 4 * a, -a, 0, -a, 0], div: 1, offset: 0);
  }
  if (st.gray) im = img.grayscale(im);

  // 5) تقويس الحواف (يتطلب PNG لدعم الشفافية)
  if (st.radius > 0) {
    final r = st.radius * math.min(im.width, im.height);
    im = img.copyCrop(im, x: 0, y: 0, width: im.width, height: im.height, radius: r);
  }

  return Uint8List.fromList(img.encodePng(im));
}

/// تبييض الخلفية (خفض نقطة البياض) وتفتيح الظلال (غاما).
img.Image _levels(img.Image im, double whiten, double shadows) {
  final white = 255 - whiten * 90;
  final gamma = 1 - shadows * 0.45;
  final lut = List<int>.generate(256, (v) {
    var x = math.min(1.0, v / white);
    x = math.pow(x, gamma).toDouble();
    return (x * 255).round().clamp(0, 255);
  });
  for (final p in im) {
    p
      ..r = lut[p.r.toInt()]
      ..g = lut[p.g.toInt()]
      ..b = lut[p.b.toInt()];
  }
  return im;
}
