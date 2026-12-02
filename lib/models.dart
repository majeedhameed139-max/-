import 'dart:convert';
import 'dart:typed_data';
import 'edit_state.dart';

/// كل الأبعاد داخلياً بالمليمتر (mm).
class DocTemplate {
  String name;
  double w, h;
  bool custom; // قوالبي المحفوظة
  DocTemplate(this.name, this.w, this.h, {this.custom = false});

  Map<String, dynamic> toJson() => {'name': name, 'w': w, 'h': h, 'custom': custom};
  factory DocTemplate.fromJson(Map m) => DocTemplate(
      m['name'], (m['w'] as num).toDouble(), (m['h'] as num).toDouble(),
      custom: m['custom'] == true);
}

class PageItem {
  final String id;
  Uint8List bytes; // الصورة بعد التعديل (أو الأصل)
  final Uint8List original; // الأصل دائماً محفوظ
  EditState? edit;
  double aspect;
  double x, y, w, h; // mm
  double rotation; // راديان
  bool lockAspect;
  bool back; // الوجه الخلفي
  int pxW, pxH;

  PageItem({
    required this.id,
    required this.bytes,
    required this.original,
    this.edit,
    required this.aspect,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.pxW,
    required this.pxH,
    this.rotation = 0,
    this.lockAspect = true,
    this.back = false,
  });

  /// نسخة (للتكرار واللصق أو لسجل التراجع).
  PageItem copy(String newId, {double dx = 0, double dy = 0}) => PageItem(
        id: newId,
        bytes: bytes,
        original: original,
        edit: edit,
        aspect: aspect,
        x: x + dx,
        y: y + dy,
        w: w,
        h: h,
        pxW: pxW,
        pxH: pxH,
        rotation: rotation,
        lockAspect: lockAspect,
        back: back,
      );

  /// الدقة الفعلية بالنقطة لكل إنش عند الحجم الحالي.
  double get dpi => pxW / (w / 25.4);

  Map<String, dynamic> toJson() => {
        'id': id,
        'orig': base64Encode(original),
        'edit': (edit == null || edit!.isDefault) ? null : edit!.toMap(),
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'rot': rotation,
        'lock': lockAspect,
        'back': back,
      };
}

class Project {
  DocTemplate template;
  bool landscape;
  double margin, gap;
  List<PageItem> items;
  Project(this.template, this.landscape, this.margin, this.gap, this.items);
}
