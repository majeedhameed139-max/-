import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'image_editor.dart';
import 'models.dart';
import 'output.dart';
import 'print_screen.dart';
import 'storage.dart';

const double kPxPerMmTrue = 96 / 25.4; // تقريبي للشاشة؛ ملف PDF هو المرجع الدقيق

class Workspace extends StatefulWidget {
  final DocTemplate template;
  final Project? initial;
  const Workspace({super.key, required this.template, this.initial});
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  late DocTemplate template = widget.template;
  List<PageItem> items = [];
  final Set<String> sel = {};
  final List<List<PageItem>> hist = [], redoL = [];
  List<PageItem> clipboard = [];
  bool landscape = false, showGrid = true, snap = false;
  int side = 0; // 0 أمامي، 1 خلفي
  double? pxPerMm; // null = ملاءمة العرض
  double margin = 5, gap = 3;
  final PrintOptions popt = PrintOptions();
  int _idc = 0;
  bool _changed = false;
  Timer? _timer;
  final FocusNode _focus = FocusNode();

  // حالة الإيماءة (حقول وليست متغيرات محلية كي لا تضيع عند إعادة البناء)
  double _w0 = 0, _h0 = 0, _r0 = 0;

  double get pageW => landscape ? 297 : 210;
  double get pageH => landscape ? 210 : 297;
  String _newId() => '${_idc++}';
  List<PageItem> get selItems => items.where((i) => sel.contains(i.id)).toList();
  List<PageItem> get visible => items.where((i) => i.back == (side == 1)).toList();
  Project get _project => Project(template, landscape, margin, gap, items);

  @override
  void initState() {
    super.initState();
    final p = widget.initial;
    if (p != null) {
      template = p.template;
      landscape = p.landscape;
      margin = p.margin;
      gap = p.gap;
      items = p.items;
      for (final i in items) {
        _idc = math.max(_idc, (int.tryParse(i.id) ?? 0) + 1);
      }
    }
    _timer = Timer.periodic(const Duration(seconds: 15), (_) async {
      if (_changed) {
        _changed = false;
        try {
          await autosave(_project);
        } catch (_) {}
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _toast(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  // ---------- السجل: تراجع / إعادة ----------
  List<PageItem> _snapshot() => items.map((e) => e.copy(e.id)).toList();

  void _snap() {
    hist.add(_snapshot());
    if (hist.length > 300) hist.removeAt(0);
    redoL.clear();
    _changed = true;
  }

  void _undo() {
    if (hist.isEmpty) return;
    redoL.add(_snapshot());
    setState(() {
      items = hist.removeLast();
      sel.removeWhere((id) => !items.any((i) => i.id == id));
    });
    _changed = true;
  }

  void _redo() {
    if (redoL.isEmpty) return;
    hist.add(_snapshot());
    setState(() {
      items = redoL.removeLast();
      sel.removeWhere((id) => !items.any((i) => i.id == id));
    });
    _changed = true;
  }

  // ---------- إضافة صور ----------
  Future<void> _pickImages() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image, withData: true, allowMultiple: true);
    if (r == null) return;
    for (final f in r.files) {
      if (f.bytes != null) await _ingest(f.bytes!);
    }
  }

  Future<void> _ingest(Uint8List bytes) async {
    if (!mounted) return;
    final res = await Navigator.push<EditResult>(
      context,
      MaterialPageRoute(builder: (_) => ImageEditor(original: bytes, targetAspect: template.w / template.h)),
    );
    if (res == null) return; // إلغاء: لا تُضاف الصورة
    final d = await decodeImageFromList(res.bytes);
    final aspect = d.width / d.height;
    _snap();
    final item = PageItem(
      id: _newId(),
      bytes: res.bytes,
      original: bytes,
      edit: res.state,
      aspect: aspect,
      x: margin,
      y: margin,
      w: template.w,
      h: template.w / aspect,
      pxW: d.width,
      pxH: d.height,
      back: side == 1,
    );
    setState(() {
      items.add(item);
      sel
        ..clear()
        ..add(item.id);
      _arrange();
    });
    if ((aspect / (template.w / template.h) - 1).abs() > 0.02 && mounted) {
      _toast('نسبة الصورة تختلف عن نسبة القالب. استخدم "قص بنسبة القالب" لمطابقتها.');
    }
  }

  Future<void> _editSelected() async {
    final s = selItems;
    if (s.length != 1) return;
    final it = s.first;
    final res = await Navigator.push<EditResult>(
      context,
      MaterialPageRoute(
          builder: (_) => ImageEditor(
              original: it.original, targetAspect: template.w / template.h, initial: it.edit)),
    );
    if (res == null) return;
    final d = await decodeImageFromList(res.bytes);
    _snap();
    setState(() {
      it.bytes = res.bytes;
      it.edit = res.state;
      it.aspect = d.width / d.height;
      it.pxW = d.width;
      it.pxH = d.height;
      it.h = it.w / it.aspect;
    });
  }

  void _arrange() {
    double x = margin, y = margin, rowH = 0;
    for (final i in visible) {
      if (x + i.w > pageW - margin && x > margin) {
        x = margin;
        y += rowH + gap;
        rowH = 0;
      }
      i.x = x;
      i.y = y;
      x += i.w + gap;
      rowH = math.max(rowH, i.h);
    }
  }

  // ---------- نسخ / لصق / حذف ----------
  void _copySel() => clipboard = selItems.map((e) => e.copy(e.id)).toList();

  void _paste() {
    if (clipboard.isEmpty) return;
    _snap();
    setState(() {
      sel.clear();
      for (final c in clipboard) {
        final n = c.copy(_newId(), dx: 5, dy: 5)..back = side == 1;
        items.add(n);
        sel.add(n.id);
      }
    });
  }

  void _deleteSel() {
    if (sel.isEmpty) return;
    _snap();
    setState(() {
      items.removeWhere((i) => sel.contains(i.id));
      sel.clear();
    });
  }

  void _nudge(double dx, double dy) {
    if (sel.isEmpty) return;
    _snap();
    setState(() {
      for (final i in selItems) {
        i.x += dx;
        i.y += dy;
      }
    });
  }

  Future<void> _duplicate() async {
    final s = selItems;
    if (s.isEmpty) return;
    final c = TextEditingController(text: '2');
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('عدد النسخ الإضافية'),
        content: TextField(controller: c, keyboardType: TextInputType.number),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('تكرار')),
        ],
      ),
    );
    if (ok != true) return;
    final n = (int.tryParse(c.text) ?? 1).clamp(1, 50);
    _snap();
    setState(() {
      for (final it in s) {
        for (var k = 0; k < n; k++) {
          items.add(it.copy(_newId()));
        }
      }
      _arrange();
    });
  }

  // ---------- المحاذاة والتوزيع ----------
  void _align(String op) {
    final s = selItems;
    if (s.isEmpty) return;
    _snap();
    final single = s.length == 1;
    final minX = s.map((e) => e.x).reduce(math.min), maxX = s.map((e) => e.x + e.w).reduce(math.max);
    final minY = s.map((e) => e.y).reduce(math.min), maxY = s.map((e) => e.y + e.h).reduce(math.max);
    final L = single ? margin : minX, R = single ? pageW - margin : maxX;
    final T = single ? margin : minY, B = single ? pageH - margin : maxY;
    setState(() {
      switch (op) {
        case 'l':
          for (final i in s) i.x = L;
        case 'r':
          for (final i in s) i.x = R - i.w;
        case 'ch':
          for (final i in s) i.x = (L + R) / 2 - i.w / 2;
        case 't':
          for (final i in s) i.y = T;
        case 'b':
          for (final i in s) i.y = B - i.h;
        case 'cv':
          for (final i in s) i.y = (T + B) / 2 - i.h / 2;
        case 'cpx':
          final d = pageW / 2 - (minX + maxX) / 2;
          for (final i in s) i.x += d;
        case 'cpy':
          final d = pageH / 2 - (minY + maxY) / 2;
          for (final i in s) i.y += d;
        case 'dh':
          if (s.length < 3) break;
          s.sort((a, b) => a.x.compareTo(b.x));
          final g = ((maxX - minX) - s.fold<double>(0, (a, e) => a + e.w)) / (s.length - 1);
          var x = minX;
          for (final i in s) {
            i.x = x;
            x += i.w + g;
          }
        case 'dv':
          if (s.length < 3) break;
          s.sort((a, b) => a.y.compareTo(b.y));
          final g = ((maxY - minY) - s.fold<double>(0, (a, e) => a + e.h)) / (s.length - 1);
          var y = minY;
          for (final i in s) {
            i.y = y;
            y += i.h + g;
          }
      }
    });
  }

  String? get _gapText {
    final s = selItems;
    if (s.length != 2) return null;
    final a = s[0], b = s[1];
    final gx = math.max(a.x - (b.x + b.w), b.x - (a.x + a.w));
    final gy = math.max(a.y - (b.y + b.h), b.y - (a.y + a.h));
    return 'المسافة: أفقي ${gx.toStringAsFixed(1)} ملم، عمودي ${gy.toStringAsFixed(1)} ملم';
  }

  // ---------- حوارات ----------
  Future<void> _sizeDialog() async {
    final s = selItems;
    if (s.length != 1) return;
    final it = s.first;
    String f2(double v) => v.toStringAsFixed(2);
    final w = TextEditingController(text: f2(it.w));
    final h = TextEditingController(text: f2(it.h));
    final a = TextEditingController(text: (it.rotation * 180 / math.pi).toStringAsFixed(1));
    final x = TextEditingController(text: f2(it.x));
    final y = TextEditingController(text: f2(it.y));
    Widget f(TextEditingController c, String l) => TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: l));
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('الأبعاد والموقع بالملم'),
        content: SingleChildScrollView(
            child: Column(children: [
          f(w, 'العرض'),
          f(h, 'الارتفاع'),
          f(x, 'الموقع الأفقي'),
          f(y, 'الموقع العمودي'),
          f(a, 'الدوران (درجة)'),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('تطبيق')),
        ],
      ),
    );
    if (ok != true) return;
    _snap();
    setState(() {
      final nw = double.tryParse(w.text) ?? it.w;
      final nh = double.tryParse(h.text) ?? it.h;
      if (it.lockAspect && nw != it.w) {
        it.w = nw;
        it.h = nw / it.aspect;
      } else if (it.lockAspect && nh != it.h) {
        it.h = nh;
        it.w = nh * it.aspect;
      } else {
        it.w = nw;
        it.h = nh;
      }
      it.x = double.tryParse(x.text) ?? it.x;
      it.y = double.tryParse(y.text) ?? it.y;
      it.rotation = (double.tryParse(a.text) ?? 0) * math.pi / 180;
    });
  }

  Future<void> _marginDialog() async {
    final m = TextEditingController(text: margin.toString());
    final g = TextEditingController(text: gap.toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('الهوامش والمسافات (ملم)'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: m,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'هامش الطباعة')),
          TextField(
              controller: g,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'المسافة بين الصور')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('تطبيق')),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        margin = double.tryParse(m.text) ?? margin;
        gap = double.tryParse(g.text) ?? gap;
      });
    }
  }

  void _info() {
    final s = selItems;
    if (s.length != 1) return;
    final i = s.first;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('معلومات الصورة'),
        content: Text('الأبعاد بالبكسل: ${i.pxW} × ${i.pxH}\n'
            'الحجم على الورقة: ${i.w.toStringAsFixed(1)} × ${i.h.toStringAsFixed(1)} ملم\n'
            'الدقة الفعلية: ${i.dpi.toStringAsFixed(0)} DPI\n'
            'حجم الملف: ${(i.bytes.length / 1024).toStringAsFixed(0)} كيلوبايت\n'
            'الوجه: ${i.back ? "خلفي" : "أمامي"}\n'
            'معدّلة: ${(i.edit != null && !i.edit!.isDefault) ? "نعم" : "لا"}\n\n'
            '${i.dpi < 200 ? "تنبيه: الدقة منخفضة وقد تظهر الطباعة ضعيفة. يُفضّل 200 أو أعلى." : "الدقة جيدة للطباعة."}'),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('حسناً'))],
      ),
    );
  }

  // ---------- حفظ وتصدير ----------
  Future<void> _saveProject() async {
    final ok = await saveBytes('project.mstmk', Uint8List.fromList(utf8.encode(projectToJson(_project))));
    if (ok) {
      await clearAutosave();
      _changed = false;
      if (mounted) _toast('تم حفظ المشروع');
    }
  }

  Future<void> _exportDialog() async {
    var kind = 'pdf';
    var dpi = 300;
    var q = 92.0;
    final go = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(builder: (ctx, set) {
        Widget r(String v, String t) => RadioListTile<String>(
            dense: true, value: v, groupValue: kind, title: Text(t), onChanged: (x) => set(() => kind = x!));
        return AlertDialog(
          title: const Text('تصدير'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              r('pdf', 'PDF بجودة عالية (مطابق للتصميم)'),
              r('pagePng', 'ورقة A4 كاملة PNG'),
              r('pageJpg', 'ورقة A4 كاملة JPG'),
              r('itemsPng', 'كل مستمسك PNG مستقل (ملف ZIP)'),
              r('itemsJpg', 'كل مستمسك JPG مستقل (ملف ZIP)'),
              const Divider(),
              Row(children: [
                const Text('الدقة: '),
                DropdownButton<int>(
                  value: dpi,
                  items: [150, 200, 300, 600].map((e) => DropdownMenuItem(value: e, child: Text('$e DPI'))).toList(),
                  onChanged: (v) => set(() => dpi = v!),
                ),
              ]),
              Row(children: [
                const Text('جودة JPG'),
                Expanded(
                    child: Slider(value: q, min: 50, max: 100, divisions: 10, label: '${q.round()}', onChanged: (v) => set(() => q = v))),
              ]),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تصدير')),
          ],
        );
      }),
    );
    if (go != true || items.isEmpty) return;
    _toast('جارٍ التصدير...');
    try {
      if (kind == 'pdf') {
        final b = await buildPdf(items: items, landscape: landscape, opt: popt);
        await saveBytes('mustamsakat.pdf', b, ext: ['pdf']);
      } else if (kind.startsWith('page')) {
        final jpg = kind == 'pageJpg';
        final pages = await exportPages(
            items: items, landscape: landscape, opt: popt, dpi: dpi, jpg: jpg, quality: q.round());
        final ext = jpg ? 'jpg' : 'png';
        if (pages.length == 1) {
          await saveBytes('page.$ext', pages.first, ext: [ext]);
        } else {
          final z = Archive();
          for (var i = 0; i < pages.length; i++) {
            z.addFile(ArchiveFile('page-${i + 1}.$ext', pages[i].length, pages[i]));
          }
          await saveBytes('pages.zip', Uint8List.fromList(ZipEncoder().encode(z)!), ext: ['zip']);
        }
      } else {
        final jpg = kind == 'itemsJpg';
        final ext = jpg ? 'jpg' : 'png';
        final z = Archive();
        for (var i = 0; i < items.length; i++) {
          final b = await exportItem(items[i], dpi: dpi, jpg: jpg, quality: q.round());
          z.addFile(ArchiveFile('doc-${i + 1}-${items[i].back ? "back" : "front"}.$ext', b.length, b));
        }
        await saveBytes('documents.zip', Uint8List.fromList(ZipEncoder().encode(z)!), ext: ['zip']);
      }
    } catch (e) {
      if (mounted) _toast('تعذر التصدير: $e');
    }
  }

  void _openPrint() {
    if (items.isEmpty) return;
    Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => PrintScreen(items: items, landscape: landscape, margin: margin, options: popt)));
  }

  Future<void> _onExit() async {
    if (items.isEmpty) {
      await clearAutosave();
      if (mounted) Navigator.pop(context);
      return;
    }
    final r = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('الخروج من المشروع'),
        content: const Text('هل تريد حفظ المشروع قبل الخروج؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'cancel'), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(context, 'discard'), child: const Text('خروج دون حفظ')),
          FilledButton(onPressed: () => Navigator.pop(context, 'save'), child: const Text('حفظ')),
        ],
      ),
    );
    if (r == 'save') await _saveProject();
    if (r == 'save' || r == 'discard') {
      await clearAutosave();
      if (mounted) Navigator.pop(context);
    }
  }

  // ---------- الواجهة ----------
  @override
  Widget build(BuildContext context) {
    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
      const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
      const SingleActivator(LogicalKeyboardKey.keyC, control: true): _copySel,
      const SingleActivator(LogicalKeyboardKey.keyV, control: true): _paste,
      const SingleActivator(LogicalKeyboardKey.keyA, control: true): () =>
          setState(() => sel..clear()..addAll(visible.map((e) => e.id))),
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): _saveProject,
      const SingleActivator(LogicalKeyboardKey.keyP, control: true): _openPrint,
      const SingleActivator(LogicalKeyboardKey.delete): _deleteSel,
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _nudge(-1, 0),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _nudge(1, 0),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _nudge(0, -1),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _nudge(0, 1),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () => _nudge(-10, 0),
      const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () => _nudge(10, 0),
      const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () => _nudge(0, -10),
      const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () => _nudge(0, 10),
    };
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onExit();
      },
      child: CallbackShortcuts(
        bindings: bindings,
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          child: DropTarget(
            onDragDone: (d) async {
              for (final f in d.files) {
                await _ingest(await f.readAsBytes());
              }
            },
            child: Scaffold(
              appBar: AppBar(title: Text(template.name), actions: [
                IconButton(tooltip: 'تراجع (Ctrl+Z)', onPressed: hist.isEmpty ? null : _undo, icon: const Icon(Icons.undo)),
                IconButton(tooltip: 'إعادة (Ctrl+Y)', onPressed: redoL.isEmpty ? null : _redo, icon: const Icon(Icons.redo)),
                IconButton(tooltip: 'حفظ المشروع', onPressed: _saveProject, icon: const Icon(Icons.save)),
                IconButton(tooltip: 'تصدير', onPressed: _exportDialog, icon: const Icon(Icons.ios_share)),
                IconButton(tooltip: 'معاينة وطباعة', onPressed: _openPrint, icon: const Icon(Icons.print)),
                PopupMenuButton<String>(
                  onSelected: (v) {
                    if (v == 'orient') {
                      _snap();
                      setState(() {
                        landscape = !landscape;
                        _arrange();
                      });
                    }
                    if (v == 'margin') _marginDialog();
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'orient', child: Text(landscape ? 'ورقة عمودية' : 'ورقة أفقية')),
                    const PopupMenuItem(value: 'margin', child: Text('الهوامش والمسافات')),
                  ],
                ),
              ]),
              body: Column(children: [
                _toolbar(),
                Expanded(
                  child: LayoutBuilder(builder: (context, c) {
                    final fit = (c.maxWidth - 32) / pageW;
                    final s = pxPerMm ?? fit;
                    return Listener(
                      onPointerSignal: (e) {
                        if (e is PointerScrollEvent && HardwareKeyboard.instance.isControlPressed) {
                          setState(() => pxPerMm = (pxPerMm ?? fit) * (e.scrollDelta.dy < 0 ? 1.1 : 0.9));
                        }
                      },
                      child: Container(
                        color: Colors.grey.shade300,
                        child: SingleChildScrollView(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Padding(padding: const EdgeInsets.all(16), child: _page(s)),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
                if (sel.isNotEmpty) _selectedBar(),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, label: Text('الوجه الأمامي')),
              ButtonSegment(value: 1, label: Text('الوجه الخلفي')),
            ],
            selected: {side},
            onSelectionChanged: (v) => setState(() {
              side = v.first;
              sel.clear();
            }),
          ),
          TextButton.icon(onPressed: _pickImages, icon: const Icon(Icons.add_photo_alternate), label: const Text('إضافة صورة')),
          TextButton(onPressed: () => setState(() => pxPerMm = null), child: const Text('ملاءمة')),
          TextButton(onPressed: () => setState(() => pxPerMm = kPxPerMmTrue), child: const Text('1:1')),
          IconButton(onPressed: () => setState(() => pxPerMm = (pxPerMm ?? 2) * 1.25), icon: const Icon(Icons.zoom_in)),
          IconButton(onPressed: () => setState(() => pxPerMm = (pxPerMm ?? 2) / 1.25), icon: const Icon(Icons.zoom_out)),
          FilterChip(label: const Text('شبكة'), selected: showGrid, onSelected: (v) => setState(() => showGrid = v)),
          const SizedBox(width: 6),
          FilterChip(label: const Text('التقاط 5 ملم'), selected: snap, onSelected: (v) => setState(() => snap = v)),
          TextButton(
              onPressed: () {
                _snap();
                setState(_arrange);
              },
              child: const Text('ترتيب تلقائي')),
        ]),
      );

  Widget _selectedBar() {
    final s = selItems;
    final one = s.length == 1 ? s.first : null;
    return Material(
      elevation: 6,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_gapText != null) Padding(padding: const EdgeInsets.all(4), child: Text(_gapText!, style: const TextStyle(fontSize: 12))),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            if (one != null) IconButton(tooltip: 'تحرير الصورة', onPressed: _editSelected, icon: const Icon(Icons.tune)),
            if (one != null) IconButton(tooltip: 'الأبعاد', onPressed: _sizeDialog, icon: const Icon(Icons.straighten)),
            IconButton(tooltip: 'تكرار', onPressed: _duplicate, icon: const Icon(Icons.copy)),
            if (one != null)
              IconButton(
                  tooltip: 'قفل النسبة',
                  onPressed: () {
                    _snap();
                    setState(() => one.lockAspect = !one.lockAspect);
                  },
                  icon: Icon(one.lockAspect ? Icons.lock : Icons.lock_open)),
            IconButton(
                tooltip: 'تدوير 90',
                onPressed: () {
                  _snap();
                  setState(() {
                    for (final i in s) i.rotation += math.pi / 2;
                  });
                },
                icon: const Icon(Icons.rotate_90_degrees_cw)),
            IconButton(
                tooltip: 'إلى الأمام',
                onPressed: () {
                  _snap();
                  setState(() {
                    items.removeWhere((i) => sel.contains(i.id));
                    items.addAll(s);
                  });
                },
                icon: const Icon(Icons.flip_to_front)),
            IconButton(
                tooltip: 'إلى الخلف',
                onPressed: () {
                  _snap();
                  setState(() {
                    items.removeWhere((i) => sel.contains(i.id));
                    items.insertAll(0, s);
                  });
                },
                icon: const Icon(Icons.flip_to_back)),
            IconButton(
                tooltip: 'نقل للوجه الآخر',
                onPressed: () {
                  _snap();
                  setState(() {
                    for (final i in s) i.back = !i.back;
                    sel.clear();
                  });
                },
                icon: const Icon(Icons.swap_horiz)),
            if (one != null) IconButton(tooltip: 'معلومات الصورة', onPressed: _info, icon: const Icon(Icons.info_outline)),
            PopupMenuButton<String>(
              tooltip: 'محاذاة وتوزيع',
              icon: const Icon(Icons.align_horizontal_left),
              onSelected: _align,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'l', child: Text('محاذاة لليسار')),
                PopupMenuItem(value: 'ch', child: Text('توسيط أفقي (للمجموعة)')),
                PopupMenuItem(value: 'r', child: Text('محاذاة لليمين')),
                PopupMenuItem(value: 't', child: Text('محاذاة للأعلى')),
                PopupMenuItem(value: 'cv', child: Text('توسيط عمودي (للمجموعة)')),
                PopupMenuItem(value: 'b', child: Text('محاذاة للأسفل')),
                PopupMenuItem(value: 'cpx', child: Text('توسيط أفقي في الصفحة')),
                PopupMenuItem(value: 'cpy', child: Text('توسيط عمودي في الصفحة')),
                PopupMenuItem(value: 'dh', child: Text('توزيع متساوٍ أفقياً (3+)')),
                PopupMenuItem(value: 'dv', child: Text('توزيع متساوٍ عمودياً (3+)')),
              ],
            ),
            IconButton(tooltip: 'حذف', onPressed: _deleteSel, icon: const Icon(Icons.delete_outline)),
            if (one != null)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('${one.w.toStringAsFixed(1)}×${one.h.toStringAsFixed(1)} ملم')),
          ]),
        ),
      ]),
    );
  }

  Widget _page(double s) {
    final other = items.where((i) => i.back != (side == 1)).toList();
    return Container(
      width: pageW * s,
      height: pageH * s,
      decoration: const BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(blurRadius: 8, color: Colors.black26)]),
      child: Stack(clipBehavior: Clip.hardEdge, children: [
        Positioned.fill(
            child: GestureDetector(
                onTap: () => setState(sel.clear),
                child: CustomPaint(painter: _PagePainter(s, pageW, pageH, showGrid, margin)))),
        // الوجه الآخر شبحياً للمساعدة في المحاذاة
        for (final i in other)
          Positioned(
            left: i.x * s,
            top: i.y * s,
            width: i.w * s,
            height: i.h * s,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.12,
                child: Transform.rotate(angle: i.rotation, child: Image.memory(i.bytes, fit: BoxFit.fill)),
              ),
            ),
          ),
        for (final i in visible) _itemWidget(i, s),
      ]),
    );
  }

  Widget _itemWidget(PageItem i, double s) {
    final isSel = sel.contains(i.id);
    return Positioned(
      left: i.x * s,
      top: i.y * s,
      width: i.w * s,
      height: i.h * s,
      child: Transform.rotate(
        angle: i.rotation,
        child: GestureDetector(
          onTap: () => setState(() {
            if (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isShiftPressed) {
              isSel ? sel.remove(i.id) : sel.add(i.id);
            } else {
              sel
                ..clear()
                ..add(i.id);
            }
          }),
          onLongPress: () => setState(() => isSel ? sel.remove(i.id) : sel.add(i.id)), // تحديد متعدد باللمس
          onScaleStart: (d) {
            _snap();
            if (!isSel) {
              sel
                ..clear()
                ..add(i.id);
            }
            _w0 = i.w;
            _h0 = i.h;
            _r0 = i.rotation;
          },
          onScaleUpdate: (d) => setState(() {
            final moving = selItems;
            final dx = d.focalPointDelta.dx / s, dy = d.focalPointDelta.dy / s;
            for (final m in moving) {
              m.x += dx;
              m.y += dy;
              if (snap && moving.length == 1) {
                m.x = (m.x / 5).round() * 5.0;
                m.y = (m.y / 5).round() * 5.0;
              }
            }
            if (d.pointerCount > 1 && moving.length == 1) {
              i.w = _w0 * d.scale;
              i.h = i.lockAspect ? i.w / i.aspect : _h0 * d.scale;
              i.rotation = _r0 + d.rotation;
            }
          }),
          child: Stack(fit: StackFit.expand, children: [
            Image.memory(i.bytes, fit: BoxFit.fill, gaplessPlayback: true),
            if (isSel)
              IgnorePointer(child: Container(decoration: BoxDecoration(border: Border.all(color: Colors.blue, width: 1.5)))),
            if (i.dpi < 200)
              Align(
                alignment: Alignment.topLeft,
                child: Container(
                  color: Colors.red,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Text('دقة ${i.dpi.toStringAsFixed(0)}', style: const TextStyle(color: Colors.white, fontSize: 9)),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// شبكة + مسطرة بالملم + حدود منطقة الطباعة.
class _PagePainter extends CustomPainter {
  final double s, pw, ph, margin;
  final bool grid;
  _PagePainter(this.s, this.pw, this.ph, this.grid, this.margin);

  @override
  void paint(Canvas canvas, Size size) {
    final thin = Paint()..color = Colors.black12..strokeWidth = 0.5;
    final tick = Paint()..color = Colors.black54..strokeWidth = 1;
    if (grid) {
      for (var mm = 10; mm < pw; mm += 10) {
        canvas.drawLine(Offset(mm * s, 0), Offset(mm * s, size.height), thin);
      }
      for (var mm = 10; mm < ph; mm += 10) {
        canvas.drawLine(Offset(0, mm * s), Offset(size.width, mm * s), thin);
      }
    }
    for (var mm = 0; mm <= pw; mm++) {
      final len = mm % 10 == 0 ? 10.0 : (mm % 5 == 0 ? 6.0 : 3.0);
      if (s >= 2 || mm % 5 == 0) canvas.drawLine(Offset(mm * s, 0), Offset(mm * s, len), tick);
      if (mm % 10 == 0 && mm > 0) _label(canvas, '${mm ~/ 10}', Offset(mm * s + 2, 10));
    }
    for (var mm = 0; mm <= ph; mm++) {
      final len = mm % 10 == 0 ? 10.0 : (mm % 5 == 0 ? 6.0 : 3.0);
      if (s >= 2 || mm % 5 == 0) canvas.drawLine(Offset(0, mm * s), Offset(len, mm * s), tick);
      if (mm % 10 == 0 && mm > 0) _label(canvas, '${mm ~/ 10}', Offset(11, mm * s - 5));
    }
    final dash = Paint()..color = Colors.redAccent..style = PaintingStyle.stroke..strokeWidth = 0.8;
    canvas.drawRect(Rect.fromLTRB(margin * s, margin * s, (pw - margin) * s, (ph - margin) * s), dash);
    // خطا المنتصف
    final c = Paint()..color = Colors.blue.withOpacity(0.25)..strokeWidth = 0.7;
    canvas.drawLine(Offset(pw / 2 * s, 0), Offset(pw / 2 * s, size.height), c);
    canvas.drawLine(Offset(0, ph / 2 * s), Offset(size.width, ph / 2 * s), c);
  }

  void _label(Canvas c, String t, Offset o) {
    final tp = TextPainter(
        text: TextSpan(text: t, style: const TextStyle(fontSize: 8, color: Colors.black54)),
        textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(c, o);
  }

  @override
  bool shouldRepaint(_PagePainter o) => o.s != s || o.pw != pw || o.grid != grid || o.margin != margin;
}
